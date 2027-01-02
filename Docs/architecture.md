# Architecture and Layout

This document records the repository layout contract used when reorganising
ZenCODE. It is intentionally conservative: moving an implementation file must
not silently change a public module, executable, protocol, persistent format,
or build variant.

## Compatibility Contract

The following surface is stable unless a separately announced compatibility
migration says otherwise:

- package identity `ZenCODE` and Swift tools version 6.4;
- library products and imports `ZenCODECore`, `FeatureKit`, `ToolCore`,
  `FeatureMCPBridgeKit`, and `LocalToolsSupport`, plus the newer
  `ZenCODERuntime`: the shared runtime without the terminal UI, the
  interactive setup, ACP, and the CLI composition, for integrators that need
  none of them. `ZenCODECore` depends on `ZenCODERuntime` and re-exports it,
  so `import ZenCODECore` keeps seeing every public symbol it saw before the
  split, with the same name, signature, and isolation (see
  [Target Layout](#target-layout));
- the public API of `Sources/ZenCODERuntime/Chat`, exposed both by
  `ZenCODERuntime` and, through the re-export, by `ZenCODECore`, with the same
  guarantees; it follows semantic
  versioning (see [Embedding ZenCODECore in a Host App](embedding.md)):
  additions arrive in minor releases and breaking changes only in major
  releases; public enums are not `@frozen`, so a minor release may add cases
  and clients switch over them with a `default` case; the `@ChatSessionActor`
  isolation is part of the contract;
- executable `zen` and its ACP entry point, which speaks ACP v1 and v2 (see
  [ACP protocol versions](#acp-protocol-versions));
- on macOS, the names by which the Keychain and the privacy permissions
  recognize ZenCODE: the signing identifier `zen`, the identifier
  `com.zencode.app` of the app, and the certificate name
  `ZenCODE Local Code Signing` (see
  [macOS Code Signing](#macos-code-signing));
- the secret store of `settings.json`: the `secretsGeneration` key, the block
  format (version 1), the Keychain service `com.zencode.settings-secrets`, the
  file `settings.json.secrets`, and the systemd credential name
  `zencode-settings-secrets` (see
  [Settings and Secret Storage](#settings-and-secret-storage));
- optional feature IDs, executable product names, tool names, selection
  prefixes, source-relative paths,
  and the `--list-tools` / `--invoke` / `--preflight` JSON envelopes;
- settings, profiles, per-project agent selections, per-project subscription
  accounts (`projects/<project key>/subscriptions.json`), the project folders of
  the macOS app (`projects/<project key>/project.json`,
  `{"paths": [...], "version": 1}`), permissions, session snapshots
  (whose optional keys are omitted when absent and change no version:
  `autosaveChannel`, `"acp"` for a session ACP saved by itself,
  `skillSelectionIsExplicit`, `true` when `/skills` chose the skills of an ACP
  session, and `userMessages`, the ids of the messages ACP v2 prompts inserted),
  feature manifests, per-workspace memory graphs, and cache key formats;
- the ZenCODE crontab block markers (`# >>> ZenCODE cron >>>` /
  `# <<< ZenCODE cron <<<`), the `PATH=/usr/local/bin:/usr/bin:/bin` line that
  starts the block (it is how cron finds `zen`), the
  `# zencode-cron id=… created=…` entry marker, and the generated cron command
  layout decoded by `/cron list`. New lines run a bare `zen`; a line that runs
  `zen` by a single-quoted path is still decoded, listed, run, and removed. The
  arguments are the same for both, with `--jsonl` only for JSONL entries (lines
  written earlier always have it), then `-f '<path>'` and/or `-p '<prompt>'`, at
  least one, in that order;
- public installer entry points under `Scripts/install*.sh`.

**Announced migration: sandbox of `local.exec`.** The sandbox of `local.exec`
takes the place of the consent (see [Command Sandbox](#command-sandbox)): an
approved command runs without it, and a command that nobody approved runs in it
without a request, also without an operator and over ACP. Earlier versions asked
for consent and confined every command. `commandSandboxEnabled` in
`settings.json` turns the sandbox off. A program that uses `ZenCODERuntime` has
it only if its `main` calls `CommandSandboxHelper.runIfRequested()` first;
without the call its commands run unconfined, after the usual consent, also on
macOS, where earlier versions needed no call.

**Announced migration: API keys and sign-ins outside `settings.json`.** On macOS,
and on Linux with systemd 256 or later, the secrets of `settings.json` move to
the secret store of the system at the first start (see
[Settings and Secret Storage](#settings-and-secret-storage)). An earlier `zen`
still opens the file, but finds no API keys or sign-ins in it.

**Announced migration: ZenCRON removed.** Earlier versions built a second
executable, ZenCRON, which cron ran for scheduled prompts. It is no longer built
or needed: cron runs `zen`, which on macOS moves the run into the login session
(see [Scheduled Runs in the Login Session](#scheduled-runs-in-the-login-session)).
The lines of the ZenCODE block that run ZenCRON are converted to run `zen`.

**Announced migration: agent profile format.** Every profile in `agents.json`
now requires a `role` (`developer`, `builder`, `generic`, `planner`,
`reviewer`, `reporter`, or `tester`), and `AgentProfile`
decodes it strictly: a missing, non-string, or unknown value makes the whole
manifest invalid (`AgentProfileStoreError.invalidFile`, with a message naming
the profile and the valid roles), so setup is required: the launch prints the
reason and the file after the not-configured message, and `zen --setup` shows the
same reason and offers to rewrite the file, keeping the previous one as
`agents.json.invalid`; the default answer leaves the file as it is.
The role is never deduced from the ID or the name and there
is no automatic migration. The recommended
(system) profiles now have their role as ID instead of the former fixed UUIDs; a
profile is a system profile exactly when its ID equals its role
(`AgentProfile.isSystemProfile`), and a
project without a saved agent selection sees only those. References persisted
with the former UUIDs (saved sessions, per-project agent selections) are not
migrated: they resolve like references to a deleted profile.
The former `promoter` role and its recommended `Promoter` profile have been
removed: a manifest that still carries `"role": "promoter"` is invalid like any
other unknown value, with no automatic migration.
The former `minimal` role and its recommended `Minimal` profile have been
removed too: `generic` is the neutral role that replaces it, and a manifest that
still carries `"role": "minimal"` is invalid like any other unknown value, with
no automatic migration.

`generic` is also the role of the recommended `Assistant` profile, available on
every platform (`AgentProfileStore.genericAgentName`,
`AgentProfileStore.genericToolNames`: the `macos-tools` feature on macOS only,
`web-tools`, `memory`, `sub-agents`, and `sessions`). No role changes the memory
graph or the context of a session: every session uses the workspace graph of its
working directory, and delegates by profile, from the roster of its project.

**Announced deprecation: the plan progress flag.**
`TerminalChat.currentSessionConfiguration(allowedToolNames:includesActivePlanProgress:)`
is `@available(*, deprecated)` and stays source compatible, to be removed in a
later compatibility release (Migration Rule 7): the plan progress is in no
session configuration any more (see `ChatTurnRequest.includesActivePlanProgress`),
so the parameter has no effect.

**Announced deprecation: the sub-agent prompt-skill provider.**
`DirectSubAgentRuntime.installPromptSkillToolProvider(_:)` and
`DirectSubAgentRuntime.promptSkillToolProvider` are `@available(*, deprecated)`
and stay source compatible, to be removed in a later compatibility release
(Migration Rule 7): a delegated agent runs with the prompt skills of its own
profile, so the method has no effect and the property is always `nil`.

**Announced migration: unused Chat API.** The public symbols of
`Sources/ZenCODERuntime/Chat` that no package of the repository used (`zen` and
the rest of the root package, the macOS app in `Sources/ZenApp`, and the feature
packages in `Sources/Features`) have been removed, as an
announced exception to the semantic versioning of that API:
`ChatSessionHost.init(configuration:toolAuthorizationHandler:featureRuntime:mcpRuntime:backendFactory:userHomeDirectoryURL:sleepAssertionReason:)`
(build the runner with
`ChatSessionRuntimeFactory.makeSessionRunner(toolAuthorizationHandler:featureRuntime:mcpRuntime:backendFactory:sessionToolHost:)`
and pass it, with a `ChatSessionEnvironment`, to
`ChatSessionHost(runner:environment:sleepAssertionReason:)`);
`ChatSessionStateReducer.init(controller:defaultOrigin:epoch:)` (use
`ChatSessionStateReducer(sessionID:workingDirectory:defaultOrigin:state:epoch:)`
with the controller's `sessionID`, its `workingDirectory`, and a
`ChatSessionState` of its `selection` and `savedSessionState`);
`ChatToolConsentAuthorizer.recordAlwaysDecision(for:)`, with no replacement;
`ChatModelCatalog.providerGroups()` (use
`ChatModelCatalog.providerGroups(_:)` with `availableModels()`);
`ChatSessionEnvironment.persistsSelections` (a selection is persisted exactly
when `hostedModels` is `nil`); the case `ChatSessionNotice.agentSelectionUsage`,
which no operation presented any more; and the case `ChatTurnOrigin.headless`,
which no turn carried: the headless runner drives a controller without a slot
or a state reducer. The cache key format `app-session-cache-v2:`, which no
code produced any more, has been removed as well. The output of `zen` and the
ACP wire are unchanged.

**Breaking changes in 7.0.0: Chat API.** The major release 7.0.0 removes the
cases `structuredTasksUnavailable` and `unexpectedStructuredTasksForQuestions`
from `ChatPlanGenerationError`, which `/plan` no longer emits, and makes a
`ChatSessionStateReducer` whose `defaultOrigin` is `ChatTurnOrigin.app` keep
only the display metadata of the tool results in its log and snapshot (a failed
call keeps the description of its error); the other origins, the controller's
transcript, and the presenters keep the complete results. Both are breaking
changes of the public Chat API, which the semantic versioning above allows only
in a major release; [Migrating to 7.0.0](embedding.md#migrating-to-700)
describes the migration of a host.

**Announced migration: shared chat session controller.** The terminal chat,
ACP sessions, and the headless runner (plain text and JSONL) run every session
through one `ChatSessionController`, isolated to the `ChatSessionActor` global
actor (see `Sources/ZenCODERuntime/Chat` under [Target Layout](#target-layout)).
A host app drives the same controller through the public API (see
[Embedding ZenCODECore in a Host App](embedding.md)).

*What is shared.* The controller runs the turn pipeline: the coordinator tools
a turn adds, from the single `ChatTurnPurpose.additionalToolNames(activePlan:)`
table, `/plan` finalization, `/goal` continuation, the bounded transcript,
file-change tracking, and the mapping of runtime events onto a
`ChatSessionPresenter`. It owns the session operations that the terminal chat
used to implement itself, `/sessions` (new, save, save under a name, list,
load, delete, compact, and restore from a checkpoint), and the selections of
model, thinking level, agent (with the project's agent association), tools, and
skills (with install and uninstall),
together with the composition of the session configuration and system prompt
from them, so a channel with an interaction host offers them without terminal
code. `ChatModelCatalog` (`Chat/Models`) is the one model list of the terminal
and ACP; ACP keeps its epochs, fences, reconfiguration with rollback, and
prompt composition. The terminal's commands are adapters over the controller
that keep their public signatures, and the helpers that moved remain
forwarders. The headless runner builds its session configuration and prompt
skills from a controller instead of instantiating `TerminalChat`.

The controller also runs the slash commands that the channels share.
`ChatCommandRegistry` (`Chat/Commands/ChatCommandRegistry.swift`) lists them
as `ChatCommandDescriptor` values: who runs the command (`.shared` or
`.channel`), the `ChatCommandContext` facts the operator needs to see it,
whether it runs while a prompt is generating (and for which actions), and what
it answers while hidden. A channel sets its registry as the controller's
`commandRegistry`, and `handleCommandLine(_:context:)`
(`ChatSessionController+Commands.swift`) resolves a line there and runs it. The
shared commands (`sharedDescriptors`) are `/help`, `/models`, `/subscriptions`, `/think`,
`/agents`, `/tools`, `/skills`, `/sessions` (also `/session`), `/memory`, `/attach`,
`/open`, `/artifacts`, `/changes`, `/stats`, `/undo`, `/tasks`, `/plan`, `/goal`,
and `/review`, on the operations of `+PlanLifecycle.swift`, `+PlanLibrary.swift`,
`+GoalCommands.swift`, `+ReviewCommand.swift`, `+TasksCommand.swift`,
`+WorkspaceCommands.swift`, and `+WorkspaceReferences.swift`; the gates of the
planning commands, `commandTurn` and `superseded`, and the routing of the
replies they wait for stay in `+PlanningCommands.swift`. The commands a
channel runs itself answer `.channelCommand`, for the channel to run: the
terminal's `/telegram`, `/voice`, `/live`, `/feature`, `/cron`, and
`/exit`, which its registry declares with the `.channel` scope, and
`/tools logs`, which the shared `/tools` leaves to the channel: the terminal
shows the in-memory history of the session's tool calls, and the macOS app does
not offer it, so its `runChannelCommand` answers it as any channel command the
app does not run ("`/tools logs` is not available in the app."), and while a
turn runs the window refuses it as it refuses every `/tools` line. The macOS
app runs `/feature` and `/cron`, on `ChannelFeatureCommand` and
`ChannelCronCommand` (`Sources/ZenCODECore/ChannelCommands`): the terminal's
actions, validations, reports, and Builder prompts run on the controller
(`/feature <goal>` asks nothing and returns the creation prompt), the
confirmations and the menu of `/feature` go through the controller's
`ChatInteractionHost` (`chooseOne`, `chooseMany`), the texts and notices reach the
channel as `ChannelCommandOutput` values as they happen, and the Builder's
prompt comes back as a `ChannelCommandFollowUp` for the channel to run or to
put in its draft. `/cron` edits the same crontab block as the terminal, adds
its entries in the controller's working directory, and sends the report of a
`/cron run` to the sink of the line that started it when the job ends; the
app keeps one `ChannelCronCommand` for the process, so one `/cron run` runs at
a time, as in a terminal. The terminal runs the same two implementations: its
`/cron` is a `ChannelCronCommand` that writes through the render coordinator,
the deferred report included, and `/feature` is one `FeatureCommandRunner` for
every channel, which asks its questions through a `FeatureCommandSurface` (the
checkbox menu and the line reader of the terminal, the
`ChatInteractionHost` of the app). Both declare the one
`ChannelFeatureCommand.descriptor` and `ChannelCronCommand.descriptor`. ACP runs
`/telegram` itself too, and does the same with `/tasks`, `/changes`, and
`/undo`, all of them before the controller's dispatch of the shared commands.
The shared `runTasksCommand` runs the action, and ACP reads the graph and
answers it twice, as the text the terminal renders (`TerminalTaskGraphLayout`,
without colors) and as the standard ACP `plan` update that is a client's Tasks
section (`ACP/Routing/ZenCODEACPBridge+TasksCommand.swift`). The workspace
commands call the shared `runChangesCommand` and `runUndoCommand` under the
prompt's command fence (`ACP/Routing/ZenCODEACPBridge+WorkspaceCommands.swift`).
ACP adds the patches of `/changes diff` as Markdown `diff` blocks; the neutral
`FileChanges/FileChangeArtifactDiff.swift` (public) produces their unified diff
and Markdown fence, and the terminal uses it for its numbered artifact blocks
too; the app reads the evidence of an artifact's diff from it
(`FileChangeArtifactDiff.evidence(of:)`).

`/memory` is shared and split the same way. The shared command
(`ChatSessionController+MemoryCommand.swift`, `runMemoryCommand(line:)`) never
writes: the bare line answers `ChatSessionNotice.memoryIndex`, a
`ChatMemoryIndex` of the entries of the selected agent in the workspace graph
of the working directory, read through `MemoryService` as `memory.read` does
(the author scope of [memory.md](memory.md#ownership)): the newest 50, archived
entries included and marked, with the title and the metadata of each, never the
content or the vector. `/memory context` answers the memory block of the last
prompt (`turnMemoryBlock`, or `noTurnMemoryBlock`), `/memory verify`,
`/memory verify page <n>` and `/memory verify <id>` answer the
read-only check of [Memory Ownership and Persistence](#memory-ownership-and-persistence),
and any other argument `memoryUsage`. The terminal declares its own `.channel`-scoped
`memoryCommandDescriptor` in place of the shared one: the exact bare token opens
a modal panel (`TerminalMemoryPanelController`) on the layout and keys of
`/subagent`, `/artifacts`, and `/tools logs`, which lists every entry of the agent,
archived ones included; `/memory context`, any other argument, and the bare
command without the interactive layout run the shared command. The descriptor
sets `availableDuringGeneration` with no `generationActions`, so every
`/memory` line runs while a prompt is generating, as `/artifacts` does: the
bare command only opens the panel, `/memory context` answers the block of the
last prompt, read from the session snapshot, and a wrong argument
answers `memoryUsage`. The app's `ZenAppCommands.memory` makes the same choice.
The shared descriptor in `ChatCommandRegistry` is not touched: ACP and Telegram do not
read the availability during generation. In
the terminal the panel is the only writer: from the detail of
an entry it archives, restores, and deletes
through `MemoryService.setArchived` and `deleteEntry`, as the selected agent and
by the entry's UUID, and only where the session's effective tool grant allows
it (`memory.archive`, `memory.restore`, and `memory.archive` with
`memory.write` for the delete, asked again before every write). The rule of the
actions is one, public: `ChatMemoryEntryActions(allowedToolNames:)`
(`Chat/Contracts/ChatMemoryBrowser.swift`), which the terminal's
`TerminalChat.memoryEntryActions(allowedToolNames:)` maps to its keys. A host
browses and writes the same entries through the public facade of the same
file: `ChatSessionController.memoryBrowser()`
(`ChatSessionController+MemoryBrowser.swift`) answers a `ChatMemoryBrowser`
fixed when it is created, with the standardized working directory, the
selected agent's name as the author, the author as the memory records it, and
the actions of the grant (`selectedAllowedToolNames(discoverExternalTools:
false)`); its `page(offset:limit:matching:)` reads one entry more than the page to tell
`hasMore` (`ChatMemoryPage`), newest first with the archived entries (the entries
of a search, below, when it has a query), and its `entry(id:)`,
`setArchived(_:id:)`, and `delete(id:)` call `MemoryService` on the workspace
target as that author, without the embedding vector in what they answer. ZenApp's `ZenAppCommands.memory` replaces the shared descriptor in
place and keeps it `.shared`, with `availableDuringGeneration` and no
generation action: the window runs the exact bare token itself, before the
controller's dispatch, to show or hide its memory sidebar (also beside a
running turn), and `/memory context` and any other argument reach the shared
command, refused while a turn runs. Its `ZenAppCommands.tasks` replaces `/tasks`
in the same way, with the shared generation actions, for the bare command and its
list actions, which show or hide the tasks sidebar. Its `ZenMemorySidebarModel`
(`ZenAppSession`) asks the slot's current controller for a new browser before
each write and refuses one whose workspace or author is not the list's, or
whose actions no longer include the write; a delete reads the entry again and
refuses a changed revision, as the panel does. It is not setup
maintenance: **Clean memory** and **Rebuild memory embeddings** stay in
`zen --setup`, on whole graphs. `/sessions memory` stays an alias of
`/memory context` for the operators who type it, and no help line or completion
lists it; ZenApp's suggestions offer `/memory context`. The search of the list is
one more public rule, `ChatMemorySearchQuery` (`Chat/Contracts/ChatMemorySearchQuery.swift`),
a plain value that reads and writes nothing: its `text` is the first 200
characters of the typed text, each run of white space reduced to one space and
none at either end, with case and diacritics kept, and it carries the two
constants every host that types shares, `typingDelay` (250 ms after the last key)
and `resultLimit` (50: `MemoryTool.maximumLimit`, the constant that clamps the
`limit` of `memory.search` and `memory.read`). `ChatMemoryBrowser.search(_:)`
runs the search of `memory.search`: `MemoryService.searchEntries` as the author, on
the workspace target, with `includeArchived` and `limit: resultLimit`, so the
ranking is the tool's, BM25 fused with the semantic one when an embedding endpoint
is configured (BM25 alone when that fails), with the archived entries ranked by
BM25 in up to half of the places, by relevance, read-only (no recall
maintenance). It answers a `ChatMemorySearchResult`: the entries found, without
their vector, and `total`, how many entries the author has, archived ones
included. An empty query finds no entry and runs no search. With a query that has
text, `page(offset:limit:matching:)` slices the entries of that search in its
order, and `count(matching:)` counts them (`ChatMemoryCount`: `total` and the
entries found, at most `resultLimit`); without one they read the journal as
before, newest first. The terminal's panel searches off the session actor:
`TerminalMemoryPanelController` takes the search as `Environment.search`, which
`memorySearch` builds on a `ChatMemoryBrowser` fixed on the workspace and
author of the panel's reads and writes, and starts it `typingDelay` after the
last key that changes the query, in a task that a new key, an `Esc` that clears
the search, and the stop of the controller cancel. Its answer, the ids found, is
what `listedRecords` follows:
among the entries the panel read when it opened it keeps those found, in the
order of relevance, so the panel stays a snapshot, and the list is drawn again
focused on its first entry; while the search waits or runs, the second row of the
search says `Searching…` instead of `Matches: N of M`, and a failure is shown as
`Could not search the memory: <description>` with an empty list. ZenApp's
`ZenMemorySidebarModel` waits the same `typingDelay` (`searchDelay`) and, with a
search, reads the list as one `ChatMemoryBrowser.search(_:)` answer: no pages, at
most 50 entries, by relevance, with `hasMore` false, and with its counter made of
that same answer (`total` and the entries found); without a search it pages 30 at
a time, newest first, and counts with `count(matching:)`, read with the first page
and with every read of the list again. The search is that of `memory.search`,
not a filter of the view: it writes nothing, but with an embedding endpoint
configured the typed text goes to it.
In the terminal, the line reader routes the keys of the list's search in its
`.memoryList(isEditingSearch:isFiltered:)` mode of `SubAgentDetailMode`
(`TerminalInteractiveLineReader+Panel.swift`): while the search is typed, every
character, paste, and `Backspace` go to it instead of closing the list with `q`;
the two values of the mode only choose the help the border shows.

The plan is not only the answer of a command: every incarnation keeps an
observer of its graph events (`ACP/Updates/ACPTaskGraphObserver.swift`), so the
section follows the graph outside a prompt as the terminal's and the host app's
overviews do. A turn publishes it through its own update pipeline — the plan is
written after the content buffered before it, and the pipeline stays installed
until the turn's final section drained, so the incarnation's observer never
writes beside it — while the observer publishes every change no turn owns,
starts with the graph the session already has, and reconciles the graph of a turn
that ended by cancellation. All of them share the session's
`ACPTaskPresentation`, which sends a section once per change and refuses a plan
built from a graph older than one already written.

An ACP prompt turn publishes its file-change Summary after that final plan, as
the last text section before the prompt's reply
(`ACP/Updates/ACPFileChangeSummaryPresentation.swift`). The eager presenter
callback stays silent because the controller reports the Summary while the turn
is still running; the bridge takes it from the turn result, or from the failure
that ended the turn, and writes it through the turn's pipeline and admission
fence. Thus an error or a provider cancellation can still report the files it
changed, while an explicit `session/cancel`, a close, or a shutdown admits no
late Summary. The controller keeps it for `/changes` and `/undo` either way.

The terminal places its commands after anchors among the shared ones and adds
its own facts to the context (`.telegramEnabled` next to Chat's `.builderAgent`);
its command handlers are adapters with unchanged signatures. `/voice` is a
channel command on all models in the terminal and app; `VoiceModeSession`
selects live voice or local text-to-speech. `/live` is a channel command of the
two as well, declared once (`VoiceModeSession.liveCommandDescriptor`) and seen
with the `.chatGPTSubscription` fact: both take the facts about the
subscription accounts from `ChatSessionController.accountCommandFacts()`. ACP keeps its parser (`CoordinatorCommandParser`), its strings,
`acpReviewPrompt`, and `availableCommandsUpdate`, and routes `/plan`, `/goal`,
`/review`, and the replies they wait for onto the same operations with a
`ChatPlanningCommandPolicy` (`Chat/Commands`): its terminal values run the
terminal's sequence and its ACP values the sequence ACP had, so the ACP
`/review` still differs from the terminal's. `ZenCODEACPBridge+PlanLibrary.swift`
is gone, and the unused `ACPCommandPromptPurpose.additionalToolNames` is
removed. Before it routes a command, ACP takes a `ChatCommandFence`
(`Chat/Commands/ChatCommandFence.swift`), the controller's turn token, which
`cancelActiveTurn` invalidates; the commands write their state under the lock
of `ChatSessionStateStore` only while the fence holds, and undo their runtime
changes once it fails.

*The session host.* `Chat/Host` is the channel-neutral container of the chat
sessions of one process. A `ChatSessionHost` owns what every session shares:
the `AgentCoreSessionRunner` (a slot can run on a sibling of it, see
`usesDedicatedRunner` below), the Telegram route authority
(`TerminalTelegramSessionRouter`) and Bot API poller
(`TerminalTelegramBotDispatcher`), one of each per host, created on first use
and handed to the Telegram channel of every slot, the sleep assertion held
while any slot runs a session, and the epoch counter. A channel opens a *slot* with a
`ChatSlotDescriptor`: its identity (`ChatSlotIdentity`: `.terminal`, an
`.acpSession`, a `.window` of a host app, `.telegram`, the session of
`zen --telegram`), the working directory, and the
channel's bindings, which the slot keeps across its sessions and applies to
every controller it runs: the presenter, the interaction
(`ChatSlotInteraction`: the channel's own `ChatInteractionHost`, or a
`ChatPendingRequestHost` per incarnation), the consent authorizer, the channel
hooks, the command registry, and whether a `ChatSessionStateReducer` is
attached to each controller as it is created (`publishesState`). A slot that
brings its own host and publishes state can also publish in the snapshot what it
asks that host (`ChatSlotDescriptor.mirrorsRequests`, `package`, used by a linked
terminal: see **Link** under [Session Tools](#session-tools)). A slot runs
one *incarnation* at a time (`ChatSessionIncarnation`: the session id, the
controller, its reducer when published, and an `epoch` the host assigns from
one strictly increasing counter, never reused across slots or sessions).
`openSlot(_:)` opens a slot without a session, `openSlot(_:sessionID:)` with
its first one in one synchronous step, and `newSession(in:sessionID:)` and
`loadSavedSession(in:name:checkpointEntryID:)` replace the incarnation: the
previous controller is fenced (`cancelActiveTurn`), its reservation dropped,
its pending requests refused, and its reducer detached before the new
controller exists, so selection, plan, workflow, and transcript never carry
over, except the selection of a new session in a slot opened with
`keepsSelectionOnNewSession`, which starts from the selection of the session
it replaces (a load still restores the saved selection); the runner session
of the previous incarnation is discarded, the new one is created by the
channel. A new controller (the first session of a slot, and every later one
that does not keep the selection) starts from the selection a launch in the slot's
folder would start from (`ChatSessionController.initialSelection(for:workingDirectory:)`,
computed once for the controller and its reducer): the agent is
`ChatSessionEnvironment.startingAgent(forWorkingDirectory:)`, that is the
launch agent in the launch folder (`launchWorkingDirectory`), read without I/O,
so the terminal and `zen --telegram` start as before, and in another folder the
default developer of that folder's project, unless the launch requested an
agent (`requestedAgentName`, `--agent`), which then starts in every folder; the
model follows that agent, with the launch model as the last fallback. The
macOS app opens every session of its window, the first and each New Session,
this way, and never copies the selection of another session. A saved-session
load refuses an ID already running or being loaded in another slot, even if the
same conversation was saved under another name. A slot opened with
`ChatSlotDescriptor.usesDedicatedRunner` (default
`false`, always `true` with a `sessionToolHost`) runs its sessions on a runner of
its own: `openSlot(_:)` creates it as a sibling of the host's runner
(`AgentCoreSessionRunner.makeSiblingRunner(sessionToolHost:)`, internal), which
runs the `sessions.*` tools with the slot's host or, without one, with the host
of the runner it comes from (see [Session Tools](#session-tools)), and
`runner(in:)` returns the runner the slot runs on, its dedicated one or the
host's, and `nil` for a slot that is not open. The sibling shares what is
process-wide: the tool authorization handler, the MCP runtime with its
connected servers, the feature runtime, the backend factory, the store of the
task graphs, and the memory registry. Its backend, sessions, turn and
mutation leases, authorization router (so its access mode, which starts in
`standard` and which `setLocalExecAccessMode(_:)` sets), shared chat, and
`SessionTaskOrchestrator` are its own. A model, agent, or working-directory
change in one slot therefore never resets the backend or the sessions of
another, and the host's router of the delegated tool events is installed on
each runner and routes among the slots that run on it only.
`ChatSessionEnvironment.persistsModelSelections` (default `true`) is the
other half for a host whose sessions keep their own choices side by side: with
`false`, `/models` and `/think` change the session only and never save the
user's default model or thinking level. `adoptSessionID(_:in:)` gives the current
incarnation another id in place, keeping its controller and epoch, for a
channel that continues persisted work under the id it was persisted with before
the runtime session exists. The startup recovery of a task graph does not need
it: the graph moves into the session, which keeps its id
(`ChatSessionController.offerResumableTaskGraphs(choiceHost:)`, described with
the `Sources/ZenCODERuntime/Chat` layer under *Target Layout*), and the terminal
no longer adopts the id of the session that left the graph. A controller the host
creates carries its binding to the host, so the session replacements of the
shared commands (`/sessions new`, `/sessions` loading a saved session,
`/sessions restore`) and of `startNewSession(newSessionID:)` and
`loadSavedSession(_:checkpointEntryID:)` come back to the host as new
incarnations, with the channel hooks in their order: the first step
(`incarnationDidChange(reason:)` with `.newSessionWillStart` or
`.savedSessionWillLoad`) and the end of the planning discussion on the
controller being replaced, the rest on the new one; the id of a new session is
the slot's (`ChatSlotDescriptor.sessionIDPrefix`, `terminal` for the terminal
and `chat` otherwise, with a new lowercased UUID); a controller a channel runs
on its own still switches in place. One prompt
runs per incarnation: `reservePrompt(in:)` checks and reserves in one call of
the host, `releasePrompt(_:)` and `cancelPrompt(in:armingWorkflowRecovery:)`
end it, `holdsPrompt(_:)` tells late work whether its reservation still holds,
and `withReservedIncarnation(_:_:)` and `withLiveIncarnation(_:epoch:_:)` run
a write in the same step as the check, so a channel in another isolation
domain never splits them across a suspension and a replaced or closed
incarnation is never written into by its own late work. The host is isolated
to `ChatSessionActor`; `incarnations(in:)` streams the incarnations of a slot
to an observer, newest first when it is slow, the snapshots of a reducer the
host created end with its incarnation, and `shellSnapshots()` streams
the `ChatShellSnapshot` of the whole host (`shellSnapshot` is the current
one): the `ChatSessionSummary` of the session each slot runs, which is its
reducer's when it has one and otherwise built from the incarnation with the
reducer's rules by one function of the host, which creates no reducer for it,
and which a new or loaded session shows once, with no slot without session in
between; the `ChatSavedSessionSummary` values of the open workspaces, by
standardized URL; and a `ChatShellTelegramState` (Telegram configured by the
settings, the poller running, the slots Telegram drives). The saved sessions
and the settings are read off the chat actor, the store listed without
migrating its files, and only while a shell observes the host, until its last
stream ends: then again when a slot starts another session, when a session of
the host is saved or deleted, the settings with the poller when a slot hands
itself to Telegram, takes itself back, or closes, and on
`refreshShellSnapshot()`, never on a timer.
`closeSession(in:runtimeSession:)`
ends a slot's session and keeps the slot, `closeSlot(_:runtimeSession:)`
forgets it and shuts down the dedicated runner it owns, keeping the external
tools that the host's runner shares with it, and `shutdown()` ends every slot
before its first suspension, shuts the Telegram channels down, then the
dedicated runners (again keeping the external tools), and last the host's
runner, all of it. The task graphs stay
where they were: `SessionTaskOrchestrator` belongs to the runner (a dedicated
runner has its own, over the shared store), and the host owns
only the incarnations. The ACP bridge is an adapter over the host: one slot
per ACP session, opened with `publishesState: false`, a binding of slot,
epoch, and controller that never changes for the life of the session, the
prompt reservation and the reconfiguration held through the host, and its
own shutdown latch; the ACP wire is unchanged. The terminal is one slot: see
`Sources/ZenCODECore/TUI` below.

The working directory of a slot can be a Git worktree. For `zen --worktree
NAME`, `AgentWorktreeManager` (`Runtime/Configuration`) creates or reuses
`<support>/worktrees/<project key>/<NAME>/<repository folder name>` before the
configuration is built and passes it as the last `--working-directory`;
`AgentConfiguration.worktree` (an `AgentWorktree`) and
`ChatSessionEnvironment.worktree` record the request, so the controller adds the
`Git worktree:` section to the system prompt of the sessions whose working
directory is the worktree. The leaf keeps the repository's folder name, so the
name-based `ProjectStorageKey` is the repository's and the project memory,
sessions, task graphs, and project agents are shared with the main checkout;
`<support>/worktrees` is runtime state outside session snapshots and
checkpoints. The terminal (`TerminalChat+Worktree.swift`), when its chat ends,
and the macOS app (`ZenWorktreeClosure` in `ZenAppSession`) offer to merge,
keep, or remove the worktree and run the choice through
`AgentWorktreeManager.perform`. The app asks about the worktree of a
`--worktree` launch when its window closes or it quits, and about a worktree
opened with **New Session with Worktree**, or handed to the running app by
`zen --ui`, once its last session closed.

What an operation or a command needs from the operator goes through the
`ChatInteractionHost`, which declares its `ChatChannelCapabilities`. A
`choose…` operation asks the host for a menu and, without the matching
capability, returns the non-interactive output of its command instead.
`openExternal(_:)` takes a `ChatOpenTarget` (by default it throws `Opening
files is not supported by this channel.`), `pickAttachment(startingAt:)`
returns `nil` by default, and `pickAttachments(startingAt:)` (one or more
files, the terminal picker ticks them across folders) offers the file of
`pickAttachment(startingAt:)` by default; their capabilities are `.externalOpen` and
`.attachmentPicker`. `ChatPendingRequestHost` implements `pickAttachments(startingAt:)`
by publishing `ChatPendingRequest.Kind.pickAttachments(startingAt:)`, resolved with
`ChatPendingRequest.Answer.attachments(_:)`. The controller never asks a host without `.externalOpen`
to open anything, and the terminal declares both capabilities only when stdin
or `/dev/tty` is an interactive terminal.
`ChatSessionEnvironment.userHomeDirectoryURL` is where the picker starts and
what a leading `~` stands for in `/attach` and `/open`: the terminal, ACP, and
the headless runner pass `UserHomeDirectory.current()`, and with `nil` the `~`
is not expanded and `/attach` offers no picker. The channel's own steps
between the steps of an operation or a command go through the weakly held
`ChatSessionChannelHooks`. The steps of a session that changes are one hook,
`incarnationDidChange(reason:)`, whose `ChatIncarnationChange` names the step
and carries its data: `.newSessionWillStart` and `.newSessionDidStart` around
`/sessions new`, `.savedSessionWillLoad`, `.savedSessionWillRestore`, and
`.savedSessionDidRestore(transcript:contextWindow:)` of a saved-session load
(the terminal replays the restored transcript at the last one, so the replay
keeps its place before the loaded notice), and
`.sessionDidCompact(contextWindow:)` after `/sessions compact`. The other steps
the terminal ran between an operation and its closing notices are
`selectionDidApply(_:command:)` (with a `ChatSelectionCommand`) and
`commandContextWindow()`, and `responseLanguageShouldLock()`, which
`/plan approve` calls before its implementation turn starts; the steps of a
selection that creates the session again are `agentDidChange(_:)`,
`sessionWillCreate(reason:)`, `sessionDidCreate(reason:)`,
`modelPreloadDidEmit(_:)`, and `modelDidPreload(_:reason:)`.

The task-graph and sub-agent overviews are semantic values
(`Chat/Contracts/ChatOverviewState.swift`): `ChatTaskGraphOverview`, the graph
with its task views, signature, and significance threshold, which
`current(in:sessionID:)` reads for `/tasks` and for the ACP plan;
`ChatSubAgentOverview`; and `ChatOverviewOrigin` (`.automatic` or
`.explicit`). The presenter reserves a `ChatOverviewPublication` before the
controller waits or reads (`reserveTaskGraphOverviewPublication()`,
`reserveSubAgentOverviewPublication()`) and gets it back with
`presentTaskGraphOverview(_:origin:publication:)` and
`presentSubAgentOverview(_:origin:publication:)`, so it can drop a publication
that a later one overtook; the text of a section stays the channel's. The
controller owns the observers, `ChatTaskGraphObserver` (debounced by 150 ms
and fenced on the observed session and on the graph revision it read) and
`ChatSubAgentOverviewRefresher` (every 2 s while a blocking `agent.*` call
runs), and the channel starts and stops them: the terminal from its own
callbacks, quiescing the task-graph observer at every turn boundary
(`quiesceTaskGraphObserver()` stops it and publishes the latest graph once, and
the terminal runs it again once the turn is closed), and the Telegram channel
for the turns it presents (the sub-agent overview from its presenter's
tool-call callbacks, and on the slot of an ACP session the task-graph observer
too, from the moment it drives the slot until it stops, quiesced at the end of
each turn it presents as the terminal does: the final graph reaches the turn
that closes, and nothing the observer debounced crosses into the next one),
while ACP's own prompts and the headless runner start neither and never read the
sub-agent snapshots for an overview. ACP builds its `plan` updates and the
`tool_call` rows of its task attempts from a graph snapshot: the plan of a turn
through the turn's pipeline,
the plan of an idle graph through the incarnation's own observer of the graph
events, and the same update again with an explicit `/tasks`. The prompts
accepted while a session is busy wait in `ChatPromptQueue<Origin>`
(`Chat/Queue`), a FIFO of
`ChatQueuedPrompt<Origin>` bounded at 32 prompts whose origin type is the
channel's.

Telegram is a channel of the slot (`Chat/Channels/Telegram`), never a part of
the terminal chat and never a mirror: a slot is driven by the channel that
opened it (`ChatSlotChannel.primary`: the terminal, an ACP session, a window of
a host app) until `/telegram on` hands it to the linked chat
(`ChatSessionHost.activateTelegram(in:primaryChannelDescription:)`), and
`/telegram off` takes it back (`deactivateTelegram(in:presentingCatchUp:)`). The
slot of `zen --telegram` (`ChatSlotIdentity.telegram`) is the exception: its
primary channel is silent, and the slot is handed to the Telegram channel at
startup and never taken back. The slot's
`TelegramChannel` is created on the first `/telegram on` (at startup, for that
slot) and kept, attached or
not, for the life of the slot: it owns the control service, the validated
route lease, the linked chat, the session's topic, and the Telegram side of the
turn in progress, and it runs the turns the chat asks for through the host
(`runTelegramTurn`, internal), with the composition of the primary channel
(`ChatSessionChannelHooks.turnSessionConfiguration(for:controller:)`: the
terminal's default composition, or the editor's for an ACP slot, through
`ACPSessionChannelHooks`) and inside the environment of its turns
(`ChatSessionChannelHooks.runTurnFromAnotherChannel(controller:_:)`: none for
the terminal, which has no environment of its own; for an ACP slot the text
file system the client serves, so a file the turn writes goes to the editor's
buffer and not past it to the disk, and the prompt-skill selection of the
session's agent, both through the helpers the editor's prompts use), so a
prompt, a voice note, or a `/plan` `/goal`
`/review` from the chat runs as one typed on the primary channel.
`TelegramChannelRegistry` keeps the channels attached in the process, per bot.
Every controller of a slot presents through the slot's `ChatSlotPresenter` and
asks through its `ChatSlotInteractionHost`, which forward to the channel that
drives the slot now; a switch in the middle of a turn tells the new channel the
turn moved onto it (`ChatSlotChannelPresenter.turnDidMoveToChannel(_:)`, with
the block already streaming), asks the open requests again on the new channel,
and the ending of a turn is presented by whoever drives the slot when it ends
(`presentTurnEnding(_:in:)`). While Telegram drives the slot, the terminal
presents the ending of its own turn before it releases the turn's reservation
(`presentOwnTurnEndingInTelegram`), and a turn the channel begins waits for a
closing still in progress (`waitForFinishingTurn()`), so no turn starts from
the chat before the previous turn's outcome and summary reached it; a message
from the chat that arrives meanwhile queues (the busy gate lets it through:
`refusesMessagesAsBusy` is `false` while `isPresentingPrimaryTurnEnding`) and the channel's queue
starts again once the reservation is released
(`sessionReservationDidEnd()`). The channel's `TelegramChannelPresenter` sends
the session's output to the chat through the turn's ordered reporter
(`TerminalTelegramTurnProgressReporter`, whose closed payload surface is
`TerminalTelegramTurnPayload`): each completed reasoning block as a thinking
message (`.thought`: a plain-text `sendMessage` of `💭` and the reasoning,
which one `expandable_blockquote` entity covers whole and an `italic` entity
covers from the reasoning on, cut at 3,900 characters, never a rich message
and never parsed as Markdown or HTML); a root response
buffered by the reporter and published at the next tool boundary, or at the
reasoning block that the next content closes, so content, reasoning, and
content reach the chat in the order they were written; each root tool call as
a row of an activity message edited in place, its title
(`ToolCallPresentation.toolTitle(for:)`) and then only its outcome, `⏳`, `✅`,
or `❌` by the terminal's own criterion for ⚠️
(`ToolRenderingPolicy.toolResultIsFailure(for:result:)`, under `Presentation`),
and its elapsed time
(`ToolCallPresentation.elapsedTimeText(_:)`, the time the tool executor measured
and the result carries, `DirectAgentToolResult.elapsed`, none for a result
without one; every running row keeps room for it in the message, and a
time that would still take the message past its limit is left out), never its
arguments or result, and none for the calls the terminal does not show
(`ToolRenderingPolicy.shouldSuppressToolRendering(for:)`); and the overviews the
controller publishes: a task graph once per signature within a turn (the
progress card, edited in place and deleted when the reporter retires), and the
sub-agent overview, which the presenter asks the controller for when an
`agent.*` call starts and settles, refreshes while a blocking one runs, and
publishes once more when the model work ends, as the terminal does. An
overview is presented by signature for the presenter's life, which is the
channel's, so one equal to the last sends nothing, in this turn or a later
one; a changed one with agents becomes the turn's
`🤖 Sub-agent` status message (`.subAgentStatus`, created once per turn and
edited in place), and each partial or completed sub-agent response not sent
yet a message of its own. The responses are deduplicated by token for the
presenter's life too, not per turn: at most 512 are remembered, the least
recently presented forgotten first, and every overview refreshes the ones it
still shows before it adds new ones. What the sub-agents already show when the
channel starts driving the slot (`channelDidStartDriving()`, once per drive),
which the primary channel showed, is the backlog: the presenter reads it from
the controller, marks its responses as sent and its overview signature as the
last presented before the next publication is compared, so none of it reaches
the chat and an overview unchanged since that moment creates no status
message; only the responses and changes that come later do. Any new message
closes the activity message, and the next call opens another below it, and so
does an activity message that could not be created (a send whose outcome is
unknown fences its ledger for good: it is never edited nor created again);
editing the card or the status in place closes nothing, and a call's outcome is
written in its own row. The activity and status messages stay in the chat, and
`TerminalTelegramTurnActivity` shapes
their texts, which are model output and are never parsed as Markdown or HTML.
The turn's ending follows, with its outcome and file-change summary. The text
messages of the queue (a response, the final one included and never cut, a
sub-agent response, an authorization, the summary) leave as rich messages, as
many as their pages need (see the presentation tree below); they, the root
response buffer, and the draft are bounded at
`TerminalTelegramTurnProgressReporter.maximumRichTextLength` (130,000
characters), a memory guard above what four messages carry, so a text that
reaches it still ends with the truncation notice. The thinking message, the
activity and status messages, and the task-graph card keep the
3,900-character `maximumMessageLength`. A turn without a reporter sends its
outcome as a legacy Markdown `sendMessage`, bounded to 4,000 UTF-16 code units.
Rich messages skip Telegram's
entity detection, so the renderer marks as `bot_command` the permission commands
ZenCODE suggests, `/allow`, `/always`, and `/deny` in their own lines of the
request (`TerminalTelegramPermissionBroker.suggestedReplyRanges(in:)`).
The
chat receives the last `TelegramChannel.handoverContextEntryCount` (6) prompts
and responses as context at the handover. The catch-up of `/telegram off` is a
`ChatTelegramCatchUp`: the entries of the incarnation's log with a sequence
greater than the last one the primary channel saw, or the whole log when the
slot runs another incarnation, with the response still streaming; a channel
that renders it itself (the terminal, through `presentingCatchUp`) renders it
right after the switch and before the link stops, while the slot's presenter
holds what the turn in progress presents (`ChatSlotPresenter.holdOutput()`),
so the rest of the turn follows the catch-up, in order and whole. A slot that
publishes no state gets a reducer for the handover, seeded with the transcript
(or the runtime history when the controller keeps none) and detached once the
catch-up is read. The log and that reducer are transient: nothing of the link
is persisted. While Telegram drives the slot the primary channel is dormant:
`admitLine(_:in:dormantCommands:)` admits `/telegram` and `/telegram off`
always, as the lines that take the slot back, and what the channel passes as
`ChatSlotAdmission.DormantCommands`: `.exit` admits `/exit`, `.browsing`
admits `/artifacts` and `/memory`, with any argument
(`ChatSlotAdmission.isBrowsingCommand(_:)`: the first word of the trimmed line,
in lowercase). The default is `.exit`, which keeps the rule hosts had before;
the terminal and the app pass `[.exit, .browsing]`, and ACP passes `[]`: it has
neither `/artifacts`, `/memory`, nor `/exit` command of its own, so with
Telegram driving the session it refuses all three, `/exit` included, instead of
sending them to the model as prompts (while the editor drives the session
`/exit` stays a normal prompt). The rule lives in one place,
`ChatSlotAdmission.isAllowedWhileDormant(_:dormantCommands:)`. The host answers
`ChatSlotAdmission.dormantRefusalText` to every
other line. The consent authorizer resolves the host that asks each session's
consent by session id (`ChatToolConsentAuthorizer.setConsentHostResolver(_:)`,
installed by the host), so an *Always* given in the chat is saved like one given
on any other channel. `ChatSessionObserver`
(`Chat/Contracts`) is the presenter that observes a controller whatever
channel presents it, the reducer: `addObserver(_:)` and `removeObserver(_:)`,
read at every call by the internal `ChatObservedPresenter`, so an observer
added in the middle of a turn sees the rest of it. `SharedChatMentionParser`
(`Chat/Contracts`) parses and sanitizes live `@mentions` for every channel, and
`AgentCoreSessionRunner+SharedChatMention.swift` is the one path from the line to
the room that the terminal, the macOS app, the Telegram channel, and ACP v2 take:
the lookup of the handles, the check that the agent is still there, the delivery,
and its failure (`SharedChatOperatorDelivery`). A channel decides only when it
reads a line and how it shows the outcome.
`SharedChatMessageLabel` (`Chat/Contracts`) builds the
route label of a live message (`Worker [18:05:09] → Coordinator`) that the
terminal reader, the macOS app, and ACP render alike; while the channel drives the
slot it observes the session's shared-chat room itself, relays its messages to
the chat, and runs its auto-triggers as hidden turns. The relay is bound to the
session's room as soon as the channel starts driving, on the link's route when
that route serves the room (`TerminalTelegramRouteKey.admits(roomID:)`: its
own room, or any room when it is the `default` route, `sharedRoomID`), so the
room reaches the chat without waiting for a message from it; a route bound to
another room never binds it. Only the messages that come after the relay starts
forwarding a room
reach the chat: the room's present ones (its transcript, read before the
observation attaches) are marked as handled in the relay's ledger, atomically
with the binding (`TerminalTelegramSharedChatRelay.activate(...presentMessageIDs:)`
and `markPresent`), at the first `/telegram on`, at `/telegram on` after
`/telegram off`, after a room swap, and when the route comes back, whether the
route is shared or a topic's; a refresh of the lease on the room it already
forwards marks nothing, and a reply to a card already forwarded still reaches
its sender. The terminal's `TerminalChat+Telegram.swift`
holds the `/telegram` command, the notice sink that writes the channel's texts
(the activation text, a poll-health notice, a failure) as system or failure
messages, the status line, the dormant admission, the rendering of the
catch-up as a restored transcript, and the adoption of a turn still running
from Telegram, whose ending reaches the input loop as a generation completion
and which Esc stops through the channel (`stopTelegramTurnIfReserved`). Only
the interactive input loop hands its slot over: the line-by-line fallback,
which neither reserves its prompts nor adopts a turn, refuses `/telegram on`.
While Telegram drives the slot the loop's queue waits, whole, and no turn of
the terminal starts (the access-mode shortcut is refused as
well); `/telegram off` restarts the queue once the terminal is free. For a slot
whose session guides others, the channel also asks what only the user decides in
those sessions and runs the turns that tell of them (see
[Session Tools](#session-tools)).
ACP routes `/telegram` in `Telegram/ZenCODEACPBridge+TelegramCommand.swift`: the reply
to `/telegram on` carries the notices of the attach after the activation text
(`activateTelegramCollectingNotices`, `ACP/Telegram`), the editor's prompts are
refused with the dormant text while Telegram drives the slot (the bridge passes
`dormantCommands: []` to `admitLine`, so only `/telegram` and `/telegram off`
run; `/exit`, `/artifacts`, and `/memory` are refused too, since ACP has none of
those commands and would send them to the model as prompts), and the reply to
`/telegram off` carries the catch-up as text (`Catch-up from Telegram:` with
`You:`, `ZenCODE:`, and `ZenCODE (in progress):` lines). On ACP the editor
cannot take the slot back in the middle of a turn from Telegram, which holds
the slot's prompt reservation: `session/prompt` is refused with a text that
says so, `session/cancel` stops the turn (`stopTelegramTurnIfReserved`), and
the next `/telegram off` catches up with it; the terminal, which runs its
commands outside the reservation, adopts such a turn instead. The channel of
each slot has its own `TerminalTelegramControlService`, while every channel of
a `ChatSessionHost` shares the host's `TerminalTelegramSessionRouter` and
`TerminalTelegramBotDispatcher` (`ChatSessionHost+Telegram.swift`), so a bot
has a single long poll. The link belongs to the slot: a new or loaded session
keeps the channel, and the topic follows the session through
`rebind(sessionID:displayName:)`.

*Public API and construction points.* The Chat surface is public API under the
semver rule of this contract. It comprises `ChatSessionController`, whose
initializers are `nonisolated`; the session host (`Chat/Host`):
`ChatSessionHost` (with `RuntimeSessionDisposition`), `ChatSlotID`,
`ChatSlotIdentity`, `ChatSlotInteraction`, `ChatSlotDescriptor`,
`ChatSessionIncarnation`, `ChatSessionOperationState`,
`ChatPromptReservation`, and `ChatSessionHostError`, with the shell
(`ChatShellSnapshot`, `ChatShellTelegramState`, `shellSnapshot`,
`shellSnapshots()`, and `refreshShellSnapshot()`); the contracts `ChatSessionEnvironment`,
`ChatSessionPresenter`, `ChatSessionObserver`, `ChatSessionRuntime`,
`ChatSessionManagementRuntime`, `ChatSessionChannelHooks` (with
`ChatIncarnationChange`, `ChatSessionRecreationReason`, and
`ChatSelectionCommand`), `ChatInteractionHost`, `ChatChannelCapabilities`,
`ChatToolConsentAuthorizer`, and `ChatConsentCommandLine` (the one-line command
of a consent request, with runs that mark the executables the consent covers);
the observable state (`Chat/State`):
`ChatSessionStateReducer`, `ChatSessionSnapshot` (with `ChatTurnState`,
`ChatFileChangesState`, and `ChatSessionSummary`), `ChatTurnEntry` (with
`ChatTurnOrigin` and `ChatTurnPhase`), `ChatPendingRequestHost`, and
`ChatPendingRequest`; the notices and their payloads, with
`ChatSessionNoticeText.text(for:)`; the outcomes; `ChatTurnRequest`,
`ChatTurnResult`, and `ChatTurnFailure`; `ChatModelCatalog`;
`ChatPromptQueue` and `ChatQueuedPrompt`; `ChatCommandRegistry`,
`ChatCommandDescriptor`, and `ChatCommandContext`; `SharedChatMentionParser`
and `SharedChatMessageLabel`; and the Telegram channel: `TelegramChannel`
(with `SessionTopic`), `TelegramChannelAttachError`, `ChatSlotChannel`,
`ChatSlotAdmission`, and
`ChatTelegramCatchUp`, with the host's `activateTelegram(in:primaryChannelDescription:)`,
`deactivateTelegram(in:presentingCatchUp:)`, `telegramStatusText(in:)`, `activeChannel(in:)`,
`telegramChannel(in:)`, `telegramChannelCreatingIfNeeded(in:primaryChannelDescription:)`,
`stopTelegramTurnIfReserved(_:in:)`, and `admitLine(_:in:dormantCommands:)` (with the `ChatSlotAdmission.DormantCommands` option set). Of the controller, the session facts and state
(`sessionID`, `environment`, `modelCatalog`, `workingDirectory`, `host`,
`authorizer`, `transcript`, `selection`, `savedSessionState`, and
`activePlan`) are read-only, and `commandRegistry` and `channelHooks` are
settable. The turn (`runTurn(_:)`, `cancelActiveTurn(armingWorkflowRecovery:)`,
and `additionalToolNames(for:)`), the commands (`handleCommandLine(_:context:)`
and `pendingReplyAction(for:)`), the composition
(`currentSessionConfiguration(discoverExternalTools:responseLanguageSection:)`,
`turnSessionConfiguration(for:responseLanguageSection:)`, and the initial
agent and skill selections), the selections, the session operations, the
staged attachments, the overviews, and the observers (`addObserver(_:)`,
`removeObserver(_:)`) are public.
`turnSessionConfiguration(for:responseLanguageSection:)` composes the
configuration of one turn as the terminal does. The progress of the active
approved plan is in no configuration: a channel asks for it with
`ChatTurnRequest.includesActivePlanProgress` (the terminal, the app, and
Telegram do; ACP and the headless runner do not), and `runTurn(_:)` sends it
(`activePlanProgressSection()`) as the turn instruction of normal and `/goal`
turns, never of `/plan` and `/review` turns. It is sent only when it differs
from the section last sent (recorded once the request returned) or that section
is no longer the last progress the history carries (a compaction removed its
prompt); an earlier request of the same `/goal` turn counts as sent. The
controller forgets it when the plan loses its progress (completed, cancelled,
not approved, or without points), when a new session starts in place, and when
a saved session is loaded. A Telegram turn follows
`ChatSessionChannelHooks.turnsIncludeActivePlanProgress` (`true` by default,
`false` for ACP). A live voice link no longer receives it.
`ChatCommandFence`, `ChatPlanningCommandPolicy`, `ChatSessionStateStore`, and
`ChatCommandState` stay internal.

`ChatSessionRuntimeFactory` (`Chat/Runtime`) is the construction point of the
session runtime. The backend is chosen in one place of the runtime,
`ChatSessionRuntimeFactory.productionBackendFactory`; `zen` and a host app are
composition roots that inject it; no other layer of `ZenCODERuntime` or
`ZenCODECore` chooses a backend.
`makeSessionRunner(toolAuthorizationHandler:featureRuntime:mcpRuntime:backendFactory:sessionToolHost:)`
builds the `AgentCoreSessionRunner`, with `backendFactory` defaulting to
`productionBackendFactory` and `sessionToolHost` to `nil` (see
[Session Tools](#session-tools)). `zen` (`ZenCODEMain`) injects
`productionBackendFactory`. The chat of the command-line runner and the
headless runner build their runner with `makeSessionRunner`, passing the
factory they receive, or `productionBackendFactory` when it is `nil`, and a
`TerminalChat` created without a runner uses the default. The ACP bridge
builds its runner as before, with the factory it receives. The fallback of
`AgentCoreBackend.prepareBackend` for a `nil` factory stays for compatibility.
`AgentCoreBackend` hands the feature runtime of the runner to the factory in
`AgentRuntimeConfiguration.swiftFeatureRuntime` (the factory keeps its two
parameters), and `productionBackendFactory` forwards it to the remote backend:
a backend rebuilt for a change of model or agent shares that runtime instead of
creating one of its own, so the feature processes and the Xcode consent of
`xcode-tools` survive the change.
`ChatSessionHost.telegramRouter()` (`ChatSessionHost+Telegram.swift`) builds
the route authority of the Telegram settings once per host, which saves every
route change with `AgentSettingsManifestStore.saveTelegramRoutes(_:ownerUserID:)`,
and `telegramDispatcher()` the poller; the host creates the Telegram channel
of a slot on them, with a control service of its own, at the first
`activateTelegram(in:primaryChannelDescription:)`: nothing of the link is
built outside the host. `ChatSessionHost` is the construction point of the
sessions a channel runs: `zen`'s command-line runner builds one for its chat
with
`TerminalChat.makeSessionHost(configuration:sessionRunner:)` over the runner
it owns, hands it to `AgentRuntimeLauncher.runTerminalChat(…sessionHost:)`,
and shuts it down (`shutdown()`) when the chat ends, whether it returns or
throws; a `TerminalChat` created without a host builds one over the runner it
receives or creates; the ACP bridge builds one over its runner.

*Observable changes.* Apart from the ACP additions below, which are the only
extension of the ACP wire, the shape of every ACP request, reply, and
notification is unchanged, and so are the headless output and the JSONL wire
([JSONL](jsonl.md)).

- Every channel but ACP: an "always" approval is saved in `permissions.json` and covers
  its request in every session, folder, and agent
  (`LocalExecPermissionPolicy.alwaysGrant(for:)`): for `local.exec` the
  executables, in `localExecAllowedCommands`; for any other tool, and for a
  shell command whose executables cannot all be told or that writes a file with
  a redirection, the tool and the exact command text, in the optional
  `allowedOperations` (`{"tool", "command"}`). The shell writes that file, not an
  approved executable; `/dev/null`, `/dev/stdout`, `/dev/stderr`, and
  descriptors (`2>&1`) do not count.
  `ChatToolConsentAuthorizer` remembers the decisions about tools, and reads the
  file at every request (so does the Telegram channel for the access to the
  workspace folder), so an approval removed from it is asked
  again. One that cannot be saved lasts for the process. An "always" rejection
  stays in memory with the ACP key semantics (owning session
  `delegatedIdentity.rootSessionID ?? sessionID`, tool, working directory,
  command identity, delegated identity).
- ACP: the client owns the approvals. `ACPConsentHost` declares
  `ChatChannelCapabilities.clientOwnedApprovals`, with which
  `ChatToolConsentAuthorizer` neither reads nor writes `permissions.json` and
  sends every gated call to the client. An `allow_always` it answers is kept in
  memory for the owning session, as ACP leaves the remembering to the agent. The
  rule follows the host that asks: while Telegram drives the slot, the file
  counts again.
- ACP: a turn that changes files ends with one more `agent_message_chunk`,
  the file-change summary (`🪬 Summary: …` and one line per file, without the
  terminal `/undo` hint), sent before the `stopReason` reply. It is a message
  of its own: its `messageId` is never the one of the model's text.
- ACP: a `session/prompt` no longer echoes the prompt as a `user_message_chunk`
  (the client shows the message it sent); only the history replay of
  `session/load` writes one. Every `agent_message_chunk`, `agent_thought_chunk`,
  and replayed `user_message_chunk` carries the standard `messageId` (clients
  read `_meta` for nothing), under one rule: all chunks of a message share an id
  and a change of id is a new message. Live, `ACPPromptUpdatePipeline` owns the
  rule, because it sees every update of a turn in wire order: a chunk the
  presenter writes without an id takes the id of the open message of its
  stream, or a new one (`ZenCODEACPBridge.newMessageID()`, a UUID); the text
  of the model and a block of thought are two streams, and a chunk of one ends
  the open message of the other. The open messages also end at a `tool_call`,
  a `plan` (or any other new thing the client shows), at the end of a model
  round or of the turn (`.finishThought`), and at a flush; a `tool_call_update`
  changes a row the client already shows and does not end one, so a sub-agent
  that works while the model writes does not split the text, and neither does a
  `usage_update` or other metadata. A chunk written with an id
  of its own (the answer of a command, the prelude of a command, the planning
  answer, the file-change summary) keeps it and ends the open messages, and the
  notices of one task-graph offer share one id. `ACPPromptUpdateBuffer` merges
  only chunks of the same message, so the merged chunk keeps the id, and a chunk
  of another message first emits the pending text of the previous one. In the
  replay of `session/load` every entry of the rebuilt log is its own message,
  with the id
  `<session id>#replay-<position of the entry in the rebuilt log>`
  (`ZenCODEACPBridge.replayMessageID(sessionID:index:)`), the same at every
  replay of the same history. The text of every message is as before, so a
  client that ignores `messageId` reads the same conversation.
- ACP: a tool call names its tool and lists its arguments, since clients show
  neither `name` nor `rawInput`. The `title` of a `tool_call` is
  `ToolCallPresentation.toolTitle(for:)`, the title Telegram shows
  (`ZenCODEACPBridge.toolTitle(for:)` no longer has a rule of its own):
  `<tool name> <target>`, such as `local.exec git diff --check HEAD` and
  `local.read Sources/App.swift`, where the title was the bare command for
  `local.exec` and `<action> <target>` for a tool with a presentation. The
  `kind` of a call is the ACP v1 value of what the call does, the same for every
  client (nothing reads `clientInfo` for it), decided by the one rule
  `ACPToolKind.of(_:hasFileLocations:)`, which the `tool_call`, its completion,
  and the replay of `session/load` share. A call that changes files of the
  project is one with a location and one of the core file tools
  (`local.write`, `local.append`, `local.replace`, `local.edit`,
  `local.multiEdit`, `local.applyPatch`, `local.delete`, `local.move`), or a
  tool whose [`hostContract`](#core-and-optional-features) says so
  (`fileAccess.editsFilesWhen`: an empty list for every call, otherwise only a
  call whose listed arguments are all true). The write, update, remove, and move
  tools of `xcode-tools` declare the former; for the `git.restore` of a
  `git-tools` installed earlier, the feature catalog declares `worktree` and
  `discardChanges`, with its pathspecs as locations, which are relative to
  Git's working directory, not itself a file target.
  Such a call is `delete` or `move` when the `ToolPresentationKind` of its
  presentation says so (`local.delete` and `local.move` also without a
  presentation), and `edit` otherwise, so a client can build the artifact of a
  file and its diff badge from it. A deletion with `recursive` removes a
  directory, not a file: it is `other` and names no location, in its completion
  too (`ACPToolKind.removesDirectory(_:)`), because Xcode 27.3 aborts when it
  looks up the path of a directory that was just removed. A tool names those
  files in `fileAccess.locations`, as `xcode.XcodeMV` does for its source and
  destination and their aliases; without it the host reads the argument names it
  already knows. A file a tool creates is an
  `edit` whose diff carries no `oldText`. Every other call follows the
  `ToolPresentationKind` its tool declares: `read` and `inspect` are `read`
  (also without a location), a `read` whose target has the `.url` format is
  `fetch`, `search` is `search`, and `execute` is `execute`. A tool declares
  `execute` when it runs a command or code, whichever program runs it: the
  shell, a build, a test, a snippet. Everything else is
  `other`: the other presentation kinds on a call that changes no file of the
  project (a task, a to-do, a memory entry, a sub-agent, a feature package that
  is not being built, a browser page, a directory creation such as `local.mkdir`
  and `xcode.XcodeMakeDir`) and a call without a presentation. The kinds cost
  something in Xcode, which draws a label of its own for every kind other than
  `other` and ignores our `title`: a search row reads `AgentSearch`, a command
  row reads `Terminal Command`, a reading row is only the chip of its file, and
  a read without a file may not be shown at all. This is accepted to follow the
  standard with every client. A `session/request_permission`
  carries no `kind` in its `toolCall`: it is a `ToolCallUpdate` the client
  merges into the call announced before it, and it must not change that row's
  kind; the tool authorizations ACP relays ask consent with `execute` and
  `destructive` only. For the same reason it never changes the description of
  a call the client already shows: then its `toolCall` is the call's
  `toolCallId`, `status: pending`, and the text of the consent, and nothing
  else, so the row keeps the title, the locations, and the `rawInput` it was
  presented with (the completion of the call repeats none of them, so a value
  written by the permission would stay for good). A call the client does not
  know — a request of the root session that reaches the bridge while no prompt
  presents it, or a delegated call of a session nobody announced it for — is
  described by the request itself: the title, the workspace as its location,
  and `rawInput`. If the bridge must announce a delegated destructive request
  before seeing the tool call, the announcement is `other` with no location,
  since the workspace is not the target; an `execute` request is announced as
  `execute`. `session/load` restores descriptor
  metadata for replayed calls from the built-ins and descriptors already known
  to the session; it neither discovers tools nor changes the saved history, and
  it stops replaying as soon as the session is replaced or the bridge shuts
  down, so a replacement with the same id never receives the history. The
  `content` of the `tool_call`, which was empty, is one text block
  (`ACPToolCallPresentation.argumentsText(for:agentName:)`): `Tool: <name>`,
  `Agent: <name>` for a delegated agent's call, and `Arguments:` with one
  `key: value` line per argument in key order; a value of several lines or
  longer than `ACPToolCallPresentation.maximumArgumentValueLength` (240)
  characters shows the start of its first line and how many lines and
  characters it has, and `rawInput` keeps every value whole. ACP replaces the
  content of a call with the one of its update, so the completing
  `tool_call_update` repeats the block, which makes its `content` never empty,
  then the visible result, then the lines that name the tool that changed each
  file (`ACPToolCallPresentation.fileChangesText(_:toolName:agentName:)`:
  `Files changed by <tool> [(agent <name>)]:` and one `- added|modified|deleted
  <path> (+n -m)` line per file, `(binary)` instead of the counts for a binary
  one), then the explanations and the diffs. `rawInput`, `name`, `kind`, and
  `locations` stay on the `tool_call`, and the completion still has no `title`.
- ACP: each execution of a sub-agent is one row of the session that owns the
  agent, the same for every client: a `tool_call` updated in place until its
  final state. `ACPSubAgentRowPresentation` (a value of `SessionState`) builds
  the rows from the runtime's snapshots
  (`DirectSubAgentRuntime.AgentSnapshot`), for every agent, with or without a
  task. The id is `acp:work:<agent id>:<executionRevision>`, so an agent woken
  up by a message opens a new row; the title is the agent's name and the title
  of its task in the graph, fixed in the `tool_call`; the `kind` is `other`; the
  `status` is `pending` (queued), `in_progress`, `completed`, or `failed`
  (failed, closed, or interrupted before it completed, or gone with its
  backend). Every update carries the whole `content`: the activity, then the
  final answer or the error in a block of its own. The activity
  (`ACPSubAgentActivity`) lists the tools
  (`ToolCallPresentation.toolTitle(for:)` after `✓`, `✗`, or `…`, a failed one
  with the first line of its reason), the commentary, and the shared-chat
  messages the agent receives; it keeps at most 100 entries, about 16,000 characters, and 2,000
  characters per comment or message, and is released once the final state is
  written. An execution that ended before the incarnation started has no row.
  `ACPTaskPresentation` presents the `plan` only, so the attempts of a resumed
  graph have no rows.
- ACP: the rows are followed for the whole incarnation
  (`ACP/Updates/ACPSubAgentObserver.swift`). `ensureSubAgentObserver` subscribes
  to the snapshot stream when a prompt starts, before each tool of the session's
  agent, and at each delegated tool event, so it starts as soon as a backend
  exists and starts again when the backend is replaced
  (`AgentCoreSessionRunner.subAgentBackendGeneration`; the agents of the old one
  end as `failed`). A close, a discard, a replacement, and a shutdown cancel it
  and wait for it. A tool event first reads the snapshots, so it finds the row of
  the execution it belongs to. Order comes from one writer per incarnation
  (`writeSubAgentPresentation(sessionID:epoch:)`): events and snapshots change
  the state in one synchronous step, and the writer writes one update at a time
  and builds a row's update only when its turn comes, so an update is never older
  than one already written, a `tool_call` precedes its updates, an unchanged row
  writes nothing, and an update the prompt's pipeline refuses is still written.
  The state of an execution only advances, so an old snapshot takes nothing back.
- ACP: a delegated agent's tool call has a row of its own too
  (`ACP/Updates/ACPDelegatedToolPresentation.swift`) only when it changes files
  of the project and names one (`ACPToolKind.changesFiles`; the row opens when
  the call starts), when its result carries file changes although it announced
  none (a shell command; the `tool_call` and its completion are written
  together), or when it asks a permission. Its id is
  `acp:tool:<agent id>:<call id>` (`delegatedToolCallID(agentID:toolCallID:)`),
  its title `[agent <name>] <title>` (the agent's id when it has no name), and
  its content the one above with the `Agent:` line. The prompt's presenter and
  the session's default presenter (`ACPSilentPresenter`) both hand the delegated
  tool events to `presentDelegatedToolEvent(_:sessionID:)`, inside a prompt and
  outside one. The calls the client knows belong to the incarnation
  (`SessionState.delegatedToolCalls`, an `ACPDelegatedToolCallLedger` that
  remembers at most 4,096 final calls), not to a prompt, and are updated in one
  synchronous step with the check, so two events never write one `tool_call`
  twice. The runtime drops the events of a closed agent, so the calls still open
  when an agent fails or is interrupted end with it, as `failed`, and a late
  completion writes nothing. A delegated permission request refers to the call
  its event announced; the consent host announces it itself with a `tool_call`
  right before the `session/request_permission` when the ledger does not have it
  open, and settles it (`failed` for a refused, dismissed, or unanswered request,
  `in_progress` for an allowed one until the completion closes it; a refused call
  is final, so its completion writes nothing more). Once announced the client
  knows the call, so the permission that follows carries the consent alone.
- ACP: what no prompt produces (the sub-agents' rows and calls, the shared chat,
  the workflow notices) is written by
  `writeSessionPresentation(_:sessionID:epoch:)`: through the pipeline of the
  prompt presenting the session when there is one, so it keeps its place among
  the prompt's updates, and directly to the writer otherwise, or when the
  pipeline refuses it, and only while the incarnation is live.
- ACP: a `session/request_permission` describes a call only when the client
  does not show it yet. The permission of a known call carries the consent
  alone (see above), so the row keeps the title, the locations, and the
  arguments it was presented with. The self-describing form, which the
  `tool_call` that announces a delegated call shares, titles the call as every
  tool call does: `<tool name> <command>` for the shell
  (`local.exec git diff --check HEAD`), `<tool name>: <title>` for the other
  requests (`local.delete: Delete /x`), the title alone when it already starts
  with the tool's name, and, for a delegated agent's request, the agent first
  (`[agent Worker] local.exec swift build`). Its `rawInput` is `command`,
  `workingDirectory`, and `description`: `Run shell command in <dir>` for a
  shell command, `<title> in <dir>` for every other request
  (`Push to remote in /tmp/project`). The content names the delegated agent
  that asks (`Requested by <agent>`) and shows the command whole.
- ACP: the live messages of the session's shared-chat room (the coordinator,
  the delegated agents, and the operator) are presented
  (`ACP/Updates/ACPSharedChatPresentation.swift`): `💬 **<route label>**`
  (`SharedChatMessageLabel.route(for:participantMap:)`, the label the terminal
  reader and the macOS app show) and the text. A message a sub-agent sends, to
  anyone, or one the operator receives, is an `agent_message_chunk` with its own
  `messageId`: a client may keep the content of a row closed, so nobody would
  read it there. A message of the coordinator or of the operator goes into the rows of
  the sub-agents that receive it; one for an agent that is not running waits for
  the row its next execution opens, and is written on its own when no row can
  show it (the agent is closed, or not about to run when the prompt ends). The
  `agent.message` call with which the session's agent writes to the operator,
  alone or with everybody (`DirectSubAgentRuntime.isMessageToOperator(_:)`), is
  not written live, because its title would repeat the message; one that failed
  is written, and so is every one a replay of the history finds, since the live
  messages are not kept there. A message is
  presented once per incarnation (`SessionState.presentedSharedChatMessages`,
  claimed in the synchronous step after the read, so overlapping reads never
  present one twice, and pruned to the messages the room still keeps), and only
  if it was sent after the incarnation started presenting
  (`sharedChatPresentationStart`). The bridge reads only the room's transcript
  (`AgentCoreSessionRunner.sharedChatTranscriptMessages(rootSessionID:)`) and
  never attaches an observation of the room, so no mailbox is drained, no
  auto-trigger is offered, and delivery to the agents is exactly what it is
  without the presentation. The transcript is read after every tool the
  coordinator completes (`presentToolCallCompleted`) and every tool a
  delegated agent completes, every 750 ms while a prompt runs
  (`sharedChatPollInterval`), and when the prompt ends, before the plan and
  the file-change Summary, which stays the last text section before the
  reply.
- ACP: the `/goal` workflow notices (`ChatWorkflowNotice`: awaiting reply,
  blocked, open without a question, recoverable failure), which the terminal
  writes and the ACP presenter ignored, are an `agent_message_chunk` of their
  own with the terminal's text (`ChatSessionNoticeText.text(for:)`), written
  by the prompt's presenter and, outside a prompt, by the session's default
  presenter.
- ACP: the session title (`session_info_update`) is born once, as in codex-acp.
  `session/new` sends none (no folder name as placeholder); the first
  `session/prompt` of the conversation sends the title of its text
  (`SessionState.sessionTitle`, claimed in one synchronous step, so one
  update per title) and the next prompts never change it. A `session/load` or
  `session/resume` that restores a session sends its title once after the
  reply: the name of its saved session (the `title` of `session/list`), else
  the title the first prompt of its history gives, else none (the first prompt
  then names it); the restore of a live session sends its title again.
- ACP: turns get the implementation task tools whenever an approved plan is
  open and apply legacy `todo.write` progress to it, as the terminal does.
- ACP saves model and thinking choices as the global default, as the terminal
  always did: a `session/set_model`, or a `session/set_config_option` for
  `model` or `thinking`, whose reconfiguration succeeded writes the choice to
  `settings.json` (the model with its thinking level, or the thinking level
  alone). A reconfiguration that is rolled back, or whose session was closed
  meanwhile, writes nothing, a write failure is only logged and never changes
  the reply, and with `hostedModels` nothing is ever saved.
- ACP: new sessions (`session/new`, and `session/load` or `session/resume` of
  a session ID the running process does not hold and that has no saved
  session, see below) start from that default, read when the session is
  created, and `initialize` and the configuration options report it. The
  model resolves from the client's `modelId`, then `--model`,
  then the model of the launch agent's binding when it is configured, then
  the selected (or only configured) model of `settings.json`; with
  `hostedModels` the default stays the model resolved at launch. A restored
  session with a saved session takes its model after the client's
  `modelId` and before that default, while the catalog still offers it.
  `_zencode/model/preload` without a `modelId` still preloads the model
  resolved at launch.
- ACP: a prompt `/telegram`, `/telegram on`, or `/telegram off` is a command
  of its session, answered at once with the terminal's texts (without their
  trailing newline) and never sent to the model; while the settings do not
  enable Telegram, every `/telegram` line is answered
  `ZenCODE: unknown command '/telegram'.`
- ACP: while the settings enable Telegram, `available_commands_update` lists,
  after the existing entries,
  `{"name":"telegram","description":"Telegram status, or turn it on/off for this session","input":{"hint":"on or off"}}`.
- ACP with Telegram driving the session: the linked chat runs prompts, voice
  notes, `/plan`, `/goal`, `/review`, and replies to pending questions, with
  the editor's composition (the session's configuration plus the purpose's
  tools) and environment (the client's text file system, the agent's skills),
  and accepts `/start`, `/help`, `/status`, `/changes`, `/diff`,
  `/chat`, and the permission replies; `/undo` is refused with a text that
  names the editor. A gated tool of a turn from Telegram is asked in the chat
  only; the editor receives no `session/request_permission` for it. The
  editor's `session/prompt` is answered with `ZenCODE: this session is driven
  from Telegram. Use /telegram off to take it back.` and `end_turn` while the
  session is idle, and refused with the `invalidParams` error `A turn from
  Telegram is running for this session. Send session/cancel to stop it, or
  wait for it to end, then send /telegram off.` while a turn from Telegram
  holds the reservation (the editor's own prompt keeps `A prompt is already
  running for this session.`). `session/cancel` stops a turn from Telegram
  as it stops the editor's; the chat sees `Stopped.`. The reply to
  `/telegram off` is `Telegram remote control stopped.` followed, when there
  is something to catch up with, by `Catch-up from Telegram:` (with `(new
  session <id>)` or `(older entries omitted)` when it applies) and one `You:
  …` or `ZenCODE: …` line per prompt and response, then `ZenCODE (in
  progress): …` for a response still streaming. `session/load` of a live
  session replays the runner's history, the turns run from Telegram included.
  A turn run from Telegram is saved in the session's saved session as the
  editor's turns are (see below), so a `session/load` after a restart replays
  it too.
- ACP: the Telegram link is not persisted: after `session/load` the session
  needs `/telegram on` again. The reply to `session/close` waits for the
  channel to shut down.
- ACP: the conversation of every session is persisted as a saved session of
  its project (`TerminalSavedSession` in `TerminalSessionStore`, marked
  `autosaveChannel: "acp"`), so `/sessions` lists, loads, and deletes it with
  its existing code, and a client that sends `session/load` or
  `session/resume` with only `sessionId`, `cwd`, and `mcpServers` after
  `zen --acp` restarted finds it again, as ACP makes the agent responsible
  for it (`Lifecycle/ZenCODEACPBridge+SessionPersistence.swift`). At the end
  of every editor turn, where the live session adopts the runner's snapshot
  (`refreshSessionStateIfAvailable`, under its epoch and prompt-reservation
  fences, also after `/plan load`), and after every turn from Telegram, the
  session is saved: the runner's history without the leading dynamic
  context, its system prompt (without the text the client appended, see the
  `systemPrompt` bullet below), dynamic context, and cache key, the task graph
  as the terminal's save reads it, the session's configured model (not the id
  a backend reports), agent, and thinking level, and its agent's profile tools,
  the values the terminal records for that agent, with no transcript, plans, or
  context window. The skills are the ones the session runs with. When `/skills`
  chose them, the file also holds `skillSelectionIsExplicit: true`, so a restore
  reads an empty selection as the operator's `/skills none` and not as a file
  saved without one (`restoredSkillOverride`), and the session is saved again as
  soon as the command applies the choice, not only at the end of the next turn.
  The checkpoint tree is linear from the history, or the tree of the file the
  session was restored from extended with `mergingHistory`. The task graph is
  read first; the file is then written synchronously on the bridge only while
  the same incarnation is live, so no save in progress writes after
  `session/close` or `session/delete`. The save is best effort: a failure is
  logged and never changes a reply, a turn, or the session. An empty history
  writes nothing, `sessions.json` (the index of the explicit saves) is not
  touched, and the host is told the project's saved sessions changed. The first
  save names the session after its first prompt
  (`ChatSessionController.derivedSessionName(fromFirstPromptIn:)`), else its
  id, with ` (2)`, ` (3)`, … while a saved session of another session, or an
  unreadable file, has the name; the incarnation remembers the name, the
  creation date, and the restored tree (`SessionState.savedSessionLink`,
  inherited by every same-epoch reconstruction, dropped with the entry), so
  no later save reads the file. In the restore of a session that is not live,
  a non-empty client `history` wins and the saved session is ignored;
  otherwise the saved session of the id in the project of the resolved `cwd`
  (the one marked by ACP, else the most recently saved, found by
  `TerminalSessionStore.savedSession(sessionID:workingDirectory:preferringAutosaveChannel:)`,
  which decodes only the header of each file and renames nothing) gives the
  history and the name the next saves update, and is read before the agent is
  resolved, since the agent decides the session's tool grant. The agent is
  the client's reference, else the saved one (by
  id, then by name) while the profile still exists, else the usual
  resolution; the thinking level the client's, else the saved one when the
  chosen model offers it, else the usual resolution; `preserveThinking` the
  client's, else `false`. `session/load` replays the restored history before
  its reply and `session/resume` does not; the reply is unchanged. A restore of
  an id the process does not hold needs a saved session of it or a non-empty
  `history` from the client: without either it claims and creates nothing,
  writes no file, and answers ACP `resource_not_found` (`-32002`) with the id
  in `data.sessionId` (`ACPError.sessionNotFound(_:)`, the `data` of a JSON-RPC
  error). A restore of a session the process still holds applies the
  `mcpServers` the request provides to that incarnation before anything else
  (`LiveSessionMCPServers`): the list replaces the session's whole (a server of
  it a loaded feature replaces is not installed, one already registered with
  the same configuration is kept without starting it again, one whose
  configuration changed replaces it, every other server of the incarnation is
  released), the grant is composed again from the session's own grant before
  the servers (`ACPSessionMCPComposition.requestedAllowedToolNames`, the
  request's or the agent's) and what the installed servers give, then narrowed
  by the agent, and the runner session is created again from the resulting
  configuration with its history. The composition is recorded with the entry
  (`recordMCPComposition(...)`, dropped with the incarnation, and on
  `session/close` or a replacement of the id), so a request without a list, or
  with the list the session already has, reserves and changes nothing. A
  change is a reconfiguration reserved in the host: while a prompt runs it
  answers `-32602` and `Cannot change the MCP servers of the session while a
  prompt is running.`, and a `session/close`, a replacement of the id, or a
  shutdown that lands meanwhile fences it and releases the servers it
  installed. Nothing is pruned or expires, and
  `session/close` deletes nothing.
- ACP: `initialize` declares `sessionCapabilities.close`,
  `sessionCapabilities.delete`, `sessionCapabilities.list`,
  `sessionCapabilities.options`, `sessionCapabilities.resume`, and
  `sessionCapabilities.title`.
  `session/delete` has the guards of `session/close` (`sessionId` missing is
  `invalidParams`); a live session is first closed through the same path as
  `session/close` (`closeACPSession(sessionID:)`), then every saved session of
  the id marked by ACP, in every project
  (`TerminalSessionStore.autosavedSessionFiles(sessionID:autosaveChannel:)`),
  is deleted with its `sessions.json` entry, and the host is told. The saved
  sessions of the id without the marker stay. An unknown id, or nothing to delete, answers `{}`; a file that cannot be
  removed answers the JSON-RPC internal error.
- ACP: `session/list` (`Lifecycle/ZenCODEACPBridge+SessionList.swift`) has
  only the shutdown guard, as `session/delete`: it needs no configuration,
  reads only the headers of the saved sessions marked by ACP
  (`TerminalSessionStore.autosavedSessionFiles(autosaveChannel:workingDirectory:)`),
  and creates, restores, or changes nothing, the live sessions included, so
  exactly what `session/delete` deletes is listed. A `cwd`, which must be an
  absolute path, is resolved as `session/new` and `session/load` resolve it
  (`AgentConfiguration.resolvedWorkingDirectory(rawValue:applyLaunchDirectoryFallback:)`
  without the launch-directory fallback) and selects, in its project's
  directory only, the files whose standardized `workingDirectoryPath` is that
  path; each entry then carries the client's `cwd` string. Without `cwd`,
  every project directory is read, each file only in the directory of its
  own project key. `ACPSessionList` keeps one entry per session id (the most
  recent `savedAt`, then the name `session/load` prefers, then the path),
  sorts by `savedAt` descending then `sessionId` ascending, a total order, and
  pages it by key: a page holds `ACPSessionList.pageSize` (50) entries, and
  `nextCursor` is the base64url, without padding, of a JSON object with the
  bit pattern of the last entry's `savedAt` in hexadecimal and its
  `sessionId`; the next page holds the entries strictly after that key, so
  unchanged data is walked without duplicates or gaps. `title` is the saved
  session's name and `updatedAt` its `savedAt` formatted by
  `ISO8601DateFormatter()`, as in `session_info_update`. A `cwd` or `cursor`
  that is not valid is `invalidParams`.
- ACP: `session/set_title` (`Lifecycle/ZenCODEACPBridge+SessionTitle.swift`) of
  both versions changes the name of the saved session, so there is no other place
  for a title. The choice of a free name, the new file, the removal of the old one,
  and the `savedSessionLink` of a live session are one synchronous step under the
  lock the saves of the project take, so no save writes the old name again.
  `TerminalSessionStore.renameSavedSessionFile(_:to:autosaveChannel:)` writes the
  new file first and removes only one that ACP saved: a session the user saved
  keeps its name, and its conversation gets a copy of ACP's. It waits for a
  `session/close` in progress, whose turn is still to be saved, and refuses while a
  restore, which has read the old name, opens the session.
- ACP: `session/options` (`Lifecycle/ZenCODEACPBridge+SessionOptions.swift`) of
  both versions registers no lifecycle operation, because it opens nothing. What
  it answers and what the setup of the session uses come from the same functions
  (`resolvedACPAgentProfile`, `startingModel`, `sessionConfigOptions`,
  `availableCommands`): a rule that changes there changes in both. The initial
  values of a v1 `session/load` or `session/resume` of a live session are a
  reconfiguration of it (`applyInitialValuesV1`), and those of v2 are written to
  its configuration, as each version does for `session/set_config_option`; none is
  saved as a default.
- ACP: the standard `systemPrompt` (append mode) of `session/new`,
  `session/load`, and `session/resume` lets a client add its own instructions
  to the system prompt of a session
  (`Lifecycle/ZenCODEACPBridge+ClientSystemPrompt.swift`). `initialize`
  declares `sessionCapabilities.systemPrompt` as `{}` (append only, no
  `override`), next to the other session capabilities, and `_meta` carries
  nothing of it. `ZenCODEACPBridge.clientSystemPrompt(from:)` reads
  `params.systemPrompt` before a handler claims or creates anything: `null` or
  absent is no text, `{ mode: "append", content: [{ type: "text", text }, …] }`
  is the texts of the blocks joined with a blank line, and any other shape (a
  `mode` other than `append`, a `content` that is not an array or is empty, a
  block that is not a text block with a string `text`) is `invalidParams`.
  `composedPromptSections(cwd:allowedToolNames:selectedAgent:clientSystemPrompt:)`
  appends the text, after a blank line, to the system prompt
  `resolvedPromptSections` composes, whose public API and dynamic context are
  unchanged, and it is the one composition of every session of the bridge:
  `session/new`, the restore of a session that is not live, the
  reconfiguration of the MCP servers of a live session, and the mention of an
  agent. The text is `SessionState.clientSystemPrompt`, a field of the
  incarnation that every same-epoch reconstruction (refresh, mention, model,
  thinking, and MCP reconfiguration) inherits, and that a new epoch starts
  without. It is ACP presentation of the client and is never persisted: the
  saved session is written without it (`persistedSystemPrompt(_:removing:)`
  drops the suffix, a blank line and the text, from the snapshot's system
  prompt only when the prompt ends with it), since `/sessions` in the terminal
  loads a saved session's system prompt as written, and the restore of a
  session that is not live composes the prompt anew and never reads the saved
  one, so the persisted format is unchanged. A restore of a session the
  process still holds replaces the text of the incarnation with the request's,
  when it carries one that differs, as a reconfiguration reserved in the host
  (`reconcileLiveSessionClientSystemPrompt`): the prompt sections are composed
  again, a new revision is written with the runner's history, and the runner
  session is created again, while a running prompt answers `invalidParams`
  (`Cannot change the system prompt of the session while a prompt is
  running.`); a request without one keeps the text.
- ACP: the standard `additionalDirectories` of `session/new`, `session/load`,
  and `session/resume` adds workspace roots to a session
  (`Lifecycle/ZenCODEACPBridge+AdditionalDirectories.swift`). `initialize`
  declares `sessionCapabilities.additionalDirectories` as `{}`, next to the
  other session capabilities, and `_meta` carries nothing of it.
  `ZenCODEACPBridge.additionalDirectories(from:)` reads `params` before a
  handler claims or creates anything: absent, `null`, or `[]` is no root, an
  array of absolute path strings is the roots (normalized as `cwd` is,
  `AgentConfiguration.resolvedWorkingDirectory(rawValue:applyLaunchDirectoryFallback:)`
  without the launch fallback, without duplicates; they need not exist, as ACP
  does not ask for it), and any other shape (a value that is not an array, an
  element that is not a string, an empty, relative, or NUL-holding path) is
  `invalidParams`. The session's workspace is `[cwd] + additionalDirectories`:
  `cwd` stays the main directory and the base of relative paths, and is dropped
  from the list when the client repeats it. The roots are
  `SessionState.additionalDirectories`, a field of the incarnation that every
  same-epoch reconstruction inherits and that a new epoch starts without: ACP
  presentation of the client, never persisted and never restored (the request
  carries the complete list at every `session/load` and `session/resume`, and
  an omission is `[]`). Two things read it. The model: `composedPromptSections`
  (`additionalDirectories:`, the one composition of every session of the bridge)
  appends a section that names the roots to the dynamic context, not to the
  stable system prefix, and the saved session is written without it
  (`persistedDynamicContext(_:removing:)` drops the suffix, a blank line and the
  section, as `persistedSystemPrompt(_:removing:)` does for the text of
  `systemPrompt`; the restore of ACP composes the context anew and never reads the
  saved one, so the persisted format is unchanged). And the tool layer: the roots
  reach `ZenCODERuntime` through `SessionWorkspaceRoots`
  (`Tools/Direct/Executor/SessionWorkspaceRoots.swift`), a task-local with
  `package` access that carries the session id and the roots and that
  `ZenCODEACPBridge.withTurnScope(clientFiles:workspaceRoots:_:)` binds, with the
  client's text file system (`ClientTextFileSystem.current`), around the turns of
  the editor's prompts and of the slot's Telegram channel, in the one direction
  the modules depend on each other (`ZenCODECore` → `ZenCODERuntime`), with no
  public API of either module changed and nothing added to
  `AgentCoreSessionConfiguration`, the backends, or the generation clients.
  `DirectToolExecutor` honors it only for a call whose `sessionID` is the one it
  names (`SessionWorkspaceRoots.additionalDirectories(forSessionID:)`): a
  delegated agent runs in a session of its own, inside a task that inherits the
  value, and never reads it. The perimeter it widens is the consent of the local
  tools that change files (`fileMutationAuthorizationRequest`,
  `isInsideWorkspace(_:workingDirectory:additionalRoots:)`): a target is inside
  when, for the working directory or one of the roots, the path with its symlinks
  resolved, the last one too when the tool writes through it, is inside the
  resolved root by path components, so a root itself, `..`, a symlink that leads
  outside, and a lookalike sibling still ask, while a workspace opened through a
  symlink is the same by either path. The
  support directory is never part of a workspace that contains it. Reading is
  bound to no folder, and neither is the consent of `local.exec`; the
  [command sandbox](#command-sandbox) bounds the commands that run in it to these
  roots and to a few shared directories. `agent.create`'s `workingDirectory`
  stays limited to the coordinator's own directory. A restore of a session the process still
  holds replaces the roots of the incarnation with the request's, when they
  differ, as a reconfiguration reserved in the host
  (`reconcileLiveSessionAdditionalDirectories`): the prompt sections are
  composed again, a new revision is written with the runner's history, and the
  runner session is created again, while a running prompt answers
  `invalidParams` (`Cannot change the additional directories of the session
  while a prompt is running.`).
- Terminal: `/review` turns also get `tasks.create`, `tasks.list`,
  `tasks.get`, and `tasks.update`.
- Terminal: `/agents` reports `Switched to agent: <name>. Plan and task graph
  reset; conversation kept.` instead of `… Session reset.`, since the
  conversation was already kept and only the plan and the task graph are
  reset.
- Terminal without interactive input (neither stdin nor `/dev/tty` is a
  terminal): `/open <file-or-url>` no longer opens its argument and answers
  `ZenCODE: Opening files is not supported by this channel.`; a missing file
  is still reported as not found.
- Telegram with several sessions: a message in General, in a topic no route
  knows, or on the legacy route (see
  [Telegram Single-Owner Routing and Persistence](#telegram-single-owner-routing-and-persistence))
  is handled by every attached session. The permission requests have no ID:
  as in the terminal and the app they are asked one at a time
  (`serialConsentDialogs`), across the sessions of the process too, so
  `/allow`, `/always`, and `/deny` decide the one the chat shows. On such a
  shared route only the session that asked answers the reply, once per message
  (`TelegramChannelRegistry.claimPermissionReply(messageID:chatID:botID:)`).
  Duplications remain: a reply to a ForceReply card or a tap on a `/diff`
  button gets an error or a refusal from the other sessions.
- Telegram: while the chat drives a session, a turn reaches it as the terminal
  shows it, with no setting: each completed reasoning block as one
  expandable blockquote of `💭` and the reasoning (cut at
  3,900 characters), each root tool call as a row (`⏳`, then `✅` or `❌`) of
  an activity message edited in place, with the call's title and no argument
  or result, and the sub-agent overview as one `🤖 Sub-agent` status message
  per turn, edited in place.

*Corrections found on the way.*

- Selected prompt skills are kept when a `/tools` change rebuilds the session;
  the rebuild used to drop the session's skill provider.
- `/sessions delete` also removes the deleted session from the
  `sessions.json` index
  (`SavedSessionsStore.removeSavedSession(projectPath:sessionName:)`) when the
  index records it.
- Terminal: `/tasks`, `/tasks status`, `/tasks list`, and `/tasks ls` typed
  with leading spaces now run while a prompt is generating. The action used to
  be read from the untrimmed line (`line.dropFirst("/tasks".count)`), so
  leading spaces turned it into another word and the command was refused as
  unavailable while a prompt is running;
  `ChatCommandRegistry.isAvailableDuringGeneration` reads the line without
  its leading spaces.
- ACP: the reply to `/telegram on` carries, after the activation text, the
  notices the channel presented while it attached, for example a topic that
  the Bot API did not create, instead of dropping them. Outside that window
  the channel's notices are still dropped, because ACP writes only inside
  the reply to a prompt.
- Terminal: a prompt submitted while another one was generating was queued
  and then dropped without running; it now runs when the turn in progress
  ends.
- Telegram, route without a topic (`default`): the messages of the session's
  live chat room never reached the chat, because the relay was activated with
  the route's room (`default`), not the session's, and its rebind required
  the route's room to equal the session's; the relay is now bound to the
  session's room, as soon as the channel starts driving the slot, on any route
  that serves it (`TerminalTelegramRouteKey.admits(roomID:)`), and a reply to
  a forwarded message reaches its sender. A route bound to another room is
  still refused. Only new messages are forwarded: when an activation starts
  forwarding a room to a chat (the relay's `forwardingRoute` differs from that
  room and chat: the first `/telegram on`, `/telegram on` after `/telegram off`
  or after the route was revoked, both of which unbind the relay, and a room
  swap by `/sessions new` or a load, on the shared route or a topic alike), the
  room's present messages, read before the observation attaches
  (`startSharedChatObservation()`), are marked as handled without a card
  (`activate(...presentMessageIDs:)`, `markPresent`), so the observer's replay
  of the retained transcript forwards nothing. A new lease of the pair already
  forwarded (a route refresh) marks nothing, so nothing a running observation
  has still to offer is skipped.
- Telegram: a turn driven from Telegram never published the sub-agent
  overview, since the channel's presenter did not ask the controller for it;
  it now does, as the terminal does (see above), and the dedup of the
  sub-agent responses is the presenter's, for the life of the channel and
  bounded (512, least recently presented forgotten first), not the turn's. The
  responses present when the channel starts driving the slot, already shown by
  the terminal or the editor, are marked as sent and never reach the chat.
- ACP: a turn driven from Telegram never delivered the task-graph card to the
  chat, since ACP never starts the controller's task-graph observer and the
  editor's per-prompt observer does not run then; the channel now starts it
  while it drives the slot of an ACP session, and the editor's silent presenter
  receives nothing of it. The observer is quiesced at the end of every turn the
  channel presents (`finishTurn(ending:)`), as the terminal does at its
  boundaries: the last graph is published to the turn that ends, before its
  outcome, and the observer runs again once the turn's reporting ended and
  before the next queued prompt starts, so no publication it debounced crosses
  into the next turn. The editor's Tasks section follows those turns too, through
  the incarnation's own observer of the graph events
  (`ACP/Updates/ACPTaskGraphObserver.swift`), which publishes the plan outside a
  prompt and stays silent while a prompt owns the update pipeline.

*Compatibility names.* `TerminalChatActor`, the former public name of
`ChatSessionActor`, was removed in 5.0.0: write `@ChatSessionActor`. The
internal `Terminal*` aliases are removed: `TerminalPromptPurpose`,
`TerminalPlanBrainstormingState`, `TerminalQueuedPrompt`,
`TerminalQueuedPromptMode`, `TerminalQueuedPromptBuffer`,
`TerminalSessionTranscriptTurn`, `TerminalPlanGenerationError`,
`TerminalChatCommandDescriptor`, `TerminalOpenCandidate`,
`TerminalSavedSessionCommandAction`, and `TerminalPlanPointCollector`.
`LocalExecPermissionAuthorizer` and `ACPPermissionBroker` are not deprecated:
they are the terminal's and ACP's channel adapters over
`ChatToolConsentAuthorizer`, the single consent policy.

**Migration: `search-tools` moved into the core.** The optional
feature ID `search-tools` (package `Sources/Features/SearchTools`, product
`search-tools-feature`, selection key `feature:search-tools`) is retired
explicitly. The package and its `ZenBundledFeatureCatalog` entry are removed.
The tools `search.glob`, `search.grep`, and `search.locate` keep their names and
schemas but become core tools of `zen`, implemented in `LocalToolsSupport` and
executed in-process like the file and text tools, so they are available on
macOS and Linux without installation. They form the core group `search` (title
"Search") in `/tools`, and the recommended Developer, Builder, Reviewer,
Reporter, and Planner profiles select it. As read-only core descriptors they are
kept by `readOnly` profiles such as Reviewer and Planner.

- The legacy keys `feature:search-tools` and `search-tools` remain accepted as
  aliases of `search` in `agents.json`, in tool selections, and in saved
  sessions. Nothing is rewritten at startup; the key is rewritten as `search`
  the next time profiles are saved.
- A copy installed in `~/.zencode/features/search-tools` (or under
  `ZENCODE_SUPPORT_DIRECTORY`) is ignored: it is neither loaded nor listed. The
  folder is not modified or deleted, and the user may remove it by hand.
- `zen --install-features search-tools` fails with
  `Unknown optional Swift feature: search-tools.`.
- `search.` is a reserved core namespace, like `local.` and `text.`: it cannot
  be the `toolPrefix` of an MCP bridge.
- No persisted format changes.

**Migration: stable provider keys (settings v15).** Providers are no longer
identified by UUIDs. Every provider has one stable lowercase key, derived by
`AgentRemoteProvider.providerKey(providerProfileID:protocolProfileID:)` (the
single key table; setup presets use it): `openrouter`, `openai`, `anthropic`,
`xai`, `zai`, `zai-coding-plan`, `google.gemini`, `deepseek`, `moonshot`,
`kimi-code`, `qwen`, `qwen-token-plan`, `nvidia`, `modal`, `custom`,
`chatgpt`, and `claude`. The key is the provider profile raw value, except the
subscriptions (`chatgpt`, `claude`, the prefixes their model ids already used)
and the plans that share the provider profile with their API: the Z.ai Coding
Plan (`zai-coding-plan`, profile `zai`), Kimi Code (`kimi-code`, profile
`moonshot`) and the Qwen Token Plan (`qwen-token-plan`, profile `qwen`), each
told apart from its API by a dedicated protocol profile (`zai.coding-plan`,
`moonshot.kimi-code`, `qwen.token-plan`). An id is never generated: a provider
is configured at most once, and setup refuses to add a provider whose key is already configured (it must be
reconfigured instead), so Custom exists at most once.

- `settings.json` v15: provider `id`, model `providerID`,
  `memoryEmbedding.providerID`, and the keys of `remoteAPIKeysByProviderID`
  (field name unchanged) hold provider keys. Remote API model ids are
  `<providerKey>:<modelID>` (for example `openrouter:moonshotai/kimi-k3.1-pro`);
  the model component may contain `:`, so ids are split on the first colon.
  Subscription model ids (`chatgpt:<model>`, `claude:<model>`) are unchanged. The
  `remote:<uuid>` provider group id becomes `remote:<key>`.
- `AgentProviderKeyMigration` migrates older files automatically and persists
  the result. It runs at composition start in `zen` (after argument validation,
  before the startup configuration gate, for TUI, Telegram, headless, JSONL, ACP, and
  `--setup` alike; `--help`,
  `--version`, `--doctor`, and `--install-features` stay read-only) and again
  right after a backup import. It is not part of the settings load path, so
  reads never mutate files and setup's compare-and-swap baseline stays valid.
  It owns the legacy-UUID-to-key map and commits `settings.json` and
  `agents.json` together under the shared manifest lock with the
  rollback-first journal of `ZenFileService` (atomic `0600` writes). The
  fixed UUIDs `…0003`/`…0004` and the subscription protocols map to
  `chatgpt`/`claude`; every other provider gets the key of its profiles. Model
  ids and `llmID`s of the form
  `remoteapi:<uuid>:<model>`, the selected model, the API-key map, and
  `memoryEmbedding.providerID` (dropped when it names no provider) follow. In
  `agents.json`, binding `id`/`modelID`, `defaultModelBindingID`, and the legacy
  profile `modelID`/`defaultModelID` are rewritten at JSON level, so profiles
  that fail strict decoding are kept too; references to a UUID that names no
  legacy provider are left for the next profile save, and an `agents.json` that
  is not a JSON object is left untouched. When two legacy providers map to one
  key, the first in persisted order is kept and the later one is dropped with
  its models and API key, with a warning on standard error naming it.
- The migration runs when the version is below 15 or a provider id is not a
  known key (so a legacy manifest re-saved as v15 after a failed migration is
  still healed); current files, and their `agents.json`, are never touched. A
  failure is reported on standard error and is not fatal: legacy files still
  decode (their UUIDs become lowercase string ids, consistent with the
  UUID-keyed API-key map) and the migration is retried at the next start.
- Saved sessions are not migrated: a `remoteapi:<uuid>:<model>` reference still
  restores through the model-component fallback of `ChatModelCatalog.modelReferences`.
  The `remoteapimodel:<uuid>` and `remoteapi:<uuid>` spellings are no longer
  documented for `--model` / `ZENCODE_AGENT_MODEL`; use `<provider>:<model>`.

**Subscription accounts (settings v15, additive).** The ChatGPT and Claude
subscriptions can have several named accounts; the models stay the provider's.

- `settings.json`: the first account keeps its tokens in
  `chatGPTSubscriptionCredentials` / `anthropicSubscriptionCredentials` and has
  the constant id `AgentSubscriptionAccountsManifest.primaryAccountID`, so
  existing files need no rewrite. The additive `subscriptionAccounts` key
  (`AgentSubscriptionAccountsManifest`, keyed `chatgpt` / `claude`) holds its
  name and the further accounts (`AgentSubscriptionAccount`: UUID, name, tokens);
  no account is stored under two keys. These are the keys of the manifest; where
  the system has a secret store, the tokens are not in the file (see
  [Settings and Secret Storage](#settings-and-secret-storage)). Every manifest
  reconstruction (store, migration, setup sections) carries the key. `AgentSettingsManifestStore.save…SubscriptionCredentials(_:accountID:)`
  writes one account only, and an id that names no account writes nothing.
- `ProjectSubscriptionSelectionStore` keeps the choice of each project in
  `projects/<project key>/subscriptions.json` (`{"version":1,"subscriptions":{<provider key>: <UUID>}}`),
  written with a read-modify-write under the manifest lock and an atomic
  replacement. `activeSubscriptionID` resolves environment credentials (no
  account), then the project's choice while its account exists, then the first
  account.
- `AgentRemoteBackendFactory` resolves the account once, when it builds a
  subscription backend, from the configuration's working directory, and passes
  it to `ChatGPTSubscriptionGenerationClient` / `AnthropicSubscriptionGenerationClient`
  (`subscriptionAccountID`): preload, every round, and the forced refresh use
  that account, and a refresh saves to it only (the refresh coordinators are
  keyed by refresh token). Delegated backends inherit the account of each
  subscription provider above them. Nothing is read again during a turn.
- `ChatSessionController.applySubscriptionAccountChange()` (run by
  `/subscriptions` after saving the choice) clears the presented subscription
  usage (`ChatSessionPresenter.subscriptionAccountDidChange()`), stops the backend
  keeping its external tools, and recreates the session with
  `ChatSessionRecreationReason.subscriptionChanged` and the same history. A
  further account enters the ChatGPT prompt-cache identity (the first account's
  identity keeps its bytes), and `AgentRuntimeMessage.subscriptionAccountID`
  (optional, omitted when `nil`) attributes response ids and encrypted reasoning
  to the further account that produced them: a ChatGPT session created on
  another account drops them and keeps the text.

`Package.swift` remains the authoritative declaration of the SwiftPM graph,
platform conditions, products, and build flags. Every local Swift target enables
`MemberImportVisibility`: each source file must import the module that defines
members it uses, while `public import` is reserved for intentional API re-exports.
`ZenBundledFeatureCatalog` is the runtime catalog authority for optional feature
identity and for what each feature asks of its host (see
[Core and Optional Features](#core-and-optional-features)). Every catalog entry
owns a standalone SwiftPM package at its
`sourceRelativePath` under `Sources/Features`; the root `Package.swift`
intentionally declares none of their executable products or targets. Parity
checks ensure that every package has its catalog product and the marker
`// zencode:package-path` immediately above
`.package(name: "ZenCODE", path: "../../..")`. The explicit `name: "ZenCODE"`
keeps the `package: "ZenCODE"` product references valid whatever the checkout
directory is called; installation still accepts and normalizes the legacy
unnamed form. That marked dependency is rewritten when the package is installed outside the
checkout. Linux eligibility remains an explicit `isInstalledOnLinux` catalog
property, so `xcode-tools` remains visible as bundled metadata but cannot be
installed or executed there. Generic MCP bridge scaffolding and execution are
currently macOS-only; Linux eligibility must remain false for every bundled MCP
feature until `FeatureMCPBridgeKit` has a real Linux transport and lifecycle test
suite rather than an unsupported-platform stub.

`xcode-tools` is a macOS-only optional package and owns its entire integration:
MCP bridge discovery and policy, request compatibility, workspace matching,
execution, and presentation. The root graph exports no Xcode feature
product and `ZenCODECore` imports no Xcode implementation module. Linux builds
retain only the generic bundled-feature identity, description, selection aliases,
and timeout required for catalog parity; they compile no Xcode implementation or
compatibility shim.

Presentation content crosses frontend boundaries through the transient,
backend-neutral `PresentationDocument` tree under `Presentation`.
Domain presentation nodes contain only visible text and semantic blocks; they
contain no Telegram types, local file paths, reasoning records or tool payloads. Reasoning has no place in the tree:
the thinking message is a plain text with entities
(`TerminalTelegramTurnActivity.thoughtMessage(_:)`), never parsed as Markdown.
The blocks are paragraphs, headings, preformatted code, lists (bulleted, or
numbered from their own start, each item with an optional task-list box),
quotations holding blocks, tables (one alignment per column, a header row, and
cells of inline text), and dividers; inline text is plain, code, emphasis,
strong, strikethrough, or a link. Nothing the Markdown parser recognizes is
dropped: raw HTML, inline or as a block, stays as its text; only `https` and
`tg` destinations become links, an `http` one is kept as text after its label
(`label (url)`, or the URL alone when it is the label), and any other
destination keeps only the label; an image is a link labelled with its
alternative text, or with its source when it has none. Every block has a
deterministic plain-text projection (quotation lines prefixed by `> `, a
divider as `———`, one line per table row with cells joined by ` | `, `☑`/`☐`
in place of a task item's marker).
Transport adapters depend inward on
that tree: the Telegram adapter renders every block and style of it to Bot API 10.3
`InputRichMessage` wire values, while the presentation layer never imports or
names Telegram. A table wider than the API's 20 columns is sent as a `pre`
block with its plain-text projection, and content that would nest deeper than
12 levels of blocks and formatting (the API accepts 16) is flattened into its
plain text. Rich draft, thinking, and final delivery share the Telegram outbound
governor. A document larger than one rich message is split into ordered pages
(`PresentationDocument.pages(within:)`, `Presentation/PresentationDocument+Pages.swift`)
within the budget the adapter sets in one place
(`TerminalTelegramRichMessageRenderer.messageBudget`): 30,000 bytes of UTF-8
text, link URLs and table rows as their plain-text lines included, and 450
blocks, every nested block, list item, and table row counted, below the API's
32,768 characters and 500 blocks. Top-level blocks are packed in order; a block
larger than a page is split into pieces of its own kind (code by lines, then a
line by graphemes, each piece with its language; a list by items, an ordered
one numbering on; a table by rows, each piece with the header and alignments; a
quotation by its blocks, recursively; a paragraph or heading by runs, then by
whitespace and graphemes, a styled run as its plain text, a heading's later
pieces as paragraphs), and an item or a row larger than a page is its plain
text, as paragraphs. A document within the budget is its only page, unchanged.
A response takes at most four messages: the fourth then ends with a paragraph
`… Response truncated.`, in place of its last block when it does not fit after
it. The pages are sent in order under one wire effect, the generation checked
before each, the reply markup only on the last. A draft shows the last page.
An explicit 400/404 compatibility rejection of a page degrades it and every
later page to the tree's deterministic plain-text projection, without trying
rich again, each page split into messages of at most 4,000 UTF-16 code units
(after a blank line, else a line break, else whitespace, else a grapheme),
never cut; ambiguous transport/server outcomes never trigger a second send,
even after some pages were delivered. The tree is not persisted, so settings, session,
checkpoint and transcript formats remain unchanged.

The transient presentation rule also covers file-change evidence.
`FileChangeArtifactMapper` provides the backend-neutral projection consumed by
both TUI and ACP, while `SessionFileArtifactHistory` keeps the complete,
session-scoped turn history used by `/artifacts` only in memory. It is cleared at
new/load/restore boundaries and is excluded from saved sessions,
checkpoint trees, transcripts, snapshots, and ACP wire formats. TUI and ACP may
render the shared evidence differently, but path normalization, ordering,
deduplication, byte-budget fallback, and binary/uncertain evidence semantics
remain shared. The existing `Summary`, `/changes`, `/changes diff`, and ACP wire
contracts remain unchanged; `/undo` and its undo history are described in
[Selective undo and review evidence](#selective-undo-and-review-evidence). In TUI, root and delegated tool
completions record their new operation artifacts and present them only to an
open `/artifacts` panel (`TerminalArtifactsPanelController`), which reads the
controller's `fileArtifactSnapshot()` when it opens, on a "Loading… please
wait." frame like the `/tools logs` panel, and again at each live or sealed
artifact and at the end of the turn; nothing is written in the transcript, so an active
thinking/assistant stream is never interrupted. Without the interactive layout
`/artifacts` prints the history through the same Markdown renderer.
The detail of a file of the panel can show the whole file instead of its changed
lines. A turn keeps only the patch of a modified file, never its text:
`FileChangeArtifactDiff.readingWholeFile(of:)` (shared with the app) reads the
file from the worktree each time the view is asked for and takes the patch back to
get the old text, or shows the file as it is when the patch no longer fits. The
controller exposes the view as `readerMode` (`.artifactDetail(showsWholeFile:)` of
`SubAgentDetailMode`, the only mode that binds `F` to
`TerminalSubAgentDetailAction.toggleWholeFile`) and tells the terminal whenever
a switch changes it, and the diff is the `.fullFile` presentation of
`FileChangeArtifactDiff` (one hunk with every line); the other panels route
neither the mode nor the key.
Whether the operator opened an artifact row (`readed`) is presentation state of
the session as well, kept by each channel and never by the runtime: the TUI
keeps the ids of the `/artifacts` rows whose diff was shown
(`TerminalArtifactsReadState` in `TerminalChat`, bound to the epoch of the
current incarnation, so `/sessions new` and `/sessions load` start unread) and
the macOS app those of the sidebar cards opened (`ZenWindowSession`, emptied
when the window follows a new incarnation), each by the id of the single row,
so a new row of the same file starts unread. The same ids measure the
`Artifacts N` badge of the terminal composer
(`TerminalArtifactsUnreadCounter`): the rows the panel would list unread, which
it counts through the panel's own `entries(_:readEntryIDs:)`, from the finished
turns of the history and, while a turn runs, from the absolute paths its live
artifacts presented, keyed by the turn number the turn reserved — so no
watcher, poll, or extra worktree read is added, and `fileArtifactSnapshot()`,
whose peek of the turn in progress re-reads the files and runs `git diff`, is
never called for the badge during a turn. The finished turns come from
`ChatSessionController.finishedFileArtifactTurns()`, which reads the history
alone with the same session/staleness fences as the snapshot. The live
accumulation is dropped when the turn ends (`turnWillFinish`,
`presentSealedFileArtifacts`) and reset at an incarnation change, so a turn
cancelled at a zero net balance leaves no trace; until then it is an
approximation: a file whose net balance went back to zero is still counted, and
a change attributed only by the final reconciliation is counted once the turn
ends. The badge sits beside `Chat N` at the right end of the input panel's top
border, and neither is drawn while a `/subagent`, `/artifacts`, `/tools logs`, or
`/memory` panel hides the bottom layout.
Neither `FileChangeArtifact` in
`ToolCore`, `SessionFileArtifactHistory`, saved sessions, snapshots, nor ACP
carries the reading state, and the non-interactive `/artifacts` output is
unchanged.
The history reserves a stable turn number on the first live or final artifact;
it still stores only net-final turns, so reverted live turns can leave number
gaps. Pending turn tokens and per-turn agent/call deduplication are runtime-only
and invalidated on reset. Final reconciliation compares the latest live postimage
with the final bytes already read by the tracker, omitting unchanged live evidence
without hiding a subsequent opaque-tool edit to the same path. Uncertain evidence
is not treated as proof of an unchanged postimage. No watcher, polling, extra
worktree read, or wire field is introduced.

The observable session state follows the same transient rule. A
`ChatSessionStateReducer` (`Chat/State`) records what a session presents in one
ordered log per session, whose entries carry a strictly increasing `sequence`,
and publishes a `ChatSessionSnapshot` after every change; the transcript, the
tool activity, the notices, and the file-artifact history of the snapshot are
projections of that log. The log keeps the byte budget of the session transcript
(`ChatSessionController.maximumTranscriptBytes`, counted the same way) and drops
its oldest entries whole; the notices keep the latest 64. The log and the
snapshot live in memory only: they are never written to saved sessions (those
ACP saves included), session snapshots, checkpoint trees, or task checkpoints,
and they add nothing to the TUI output, the ACP wire, or the headless and JSONL
records. Since 7.0.0 a reducer with `ChatTurnOrigin.app` as its
`defaultOrigin` keeps only the display metadata of tool results in that log
(see *Breaking changes in 7.0.0: Chat API* under the Compatibility Contract). A
saved session's
log is rebuilt from its transcript when it is loaded, by the controller in one
place, and a session change starts a new epoch of the log. That rebuild
(`ChatTurnEntry.kinds(fromTranscript:)`) is also what ACP replays at
`session/load` (`session/resume` replays nothing): the prompts and blocks of
the entries rebuilt from the runtime history (the history of a live session,
or the one restored from the session's saved session or the client's
`history`), on the same wire as before, the tool calls and their results
included, as the `tool_call` and completing `tool_call_update` a live turn
writes. The rebuild
pairs a tool result with its call by id, in its turn or still open from an
earlier one, and a result without an id with the oldest call without an id
still open in its turn (with its tool name when it has one), so no restored
call stays running, and a call that reuses the id of an earlier call of the
history is replayed under its own id (`<id>#replay-<position>`, the same at
every replay), which its result carries too. A replayed prompt is followed by
one `user_message_chunk` per image the history holds, from the bytes it keeps
(the saved session of a `session/prompt` saves them with the prompt, whether
the request carried them inline or named a file of the workspace); a file the
history names is never read again, an image without bytes or larger than one
prompt attachment may be is not replayed, and nothing stands in for it.
The terminal replays a restored transcript itself,
because it renders a tool call without an id as started, pairing results by
id only, while the rebuilt log completes it, and because the rebuilt log
keeps one start of a tool call id repeated in a turn. The shell snapshot of a
host (`ChatShellSnapshot`) is transient too.

The transcript of a delegated sub-agent (`ChatSubAgentTranscript`, read with
`ChatSessionController.subAgentTranscript(agentID:)` and scoped to the
controller's session as the root session) adds no event log: it is the same
rebuild of the agent's own backend history, read from the live backend at
each call. The read completes it for presentation only, without changing the
history: an assistant message without reasoning takes the text of its
`thinking` blocks as its thought (Anthropic keeps its reasoning only there),
and when the history has a tool call, the calls take the title and
presentation of the agent's own tool descriptors, which are asked for only
in that case and only as the backend already knows them
(`AgentRuntimeBackend.knownToolDescriptors(sessionID:)`), so a read never
starts a feature's tool discovery (`--list-tools`) or the consent it can ask
for: until a feature whose tools are discovered at runtime is discovered
again after a reload of the feature bundles, only its declared tools are
known. The system prompt, the dynamic context, and the memory block are not
in that history. The only state behind the read is the elapsed time of the
tool calls, which the history does not keep: the runtime records, when it
handles a `.toolCallCompleted` of the agent, the time the tool executor
measured for the call and its result carries
(`DirectAgentToolResult.elapsed`), and keeps, only in memory in the agent's
record, the durations of the agent's most recent tool calls (at most
`DirectSubAgentRuntime.maximumRetainedToolCallDurationsPerAgent`; the oldest
are evicted first, and they survive the agent's turns and its end), exposed
as `toolDurations` by tool call id. Every backend records a tool result
before it reports the completion, so a read between the two can show a
completed call whose duration only a later read has. Once
the agent's backend is shut down (the agent was closed, cancelled, failed, or
released from standby) the read returns `nil`: the runtime keeps no copy of
the history, in the agent's record or anywhere else, and neither the history
nor the durations reach saved sessions, session snapshots, checkpoint trees,
or task checkpoints. A host that wants to show the conversation after the
agent ends keeps its own last read.

What the agent is writing is not in its history yet: the snapshots carry it, in
memory only, as `AgentSnapshot.currentThought` (the reasoning of the phase) and
`AgentSnapshot.currentMessage` (the message, raw, as it arrived so far). The
backend records a message before the snapshot drops it, so a live view compares
the two and never shows a text twice; the overviews do not read
`currentMessage` and show a message only once it is complete. The `/subagent`
detail (`TerminalSubAgentDetailController`) draws both at most every 33 ms. It
reads the transcript when a snapshot says more than that a live text grew, and
applies that snapshot and the transcript together, so no frame shows one without
the other. A frame formats only what is new: `SubAgentTranscriptRowCache` keeps
the rows of each entry, and `TerminalSubAgentLiveText` feeds the Markdown
formatter only the text added, showing what the formatter still holds back
through a finished copy of the block. Both cut rows with
`TerminalPanelRowAccumulator`, so a recorded text is laid out as it was live,
but for the typography the formatter can decide only on a whole line.

Local operation evidence may also contain a complete compact unified patch and
its counts instead of full old/new text. Compaction runs on the operation's
captured regular-file preimage and committed text, never in the mapper or TUI.
Retained text/patch limits remain 64 KiB per image or patch and 256 KiB per
operation, shared by both representations. Temporary snapshot inputs are capped
at 1 MiB per file and 4 MiB cumulatively per operation; compact-diff input scans
have a separate 4 MiB cumulative reservation. The synchronous line diff keeps
three context lines, preserves UTF-8 bytes and final-newline markers, and bounds
line count, edit distance and comparison work. Exceeded budgets produce a clear
explanation, never unavailable counts displayed as zeros. The one exception is
a text file added, deleted or modified during the turn and detected by the
workspace checkpoint: when its evidence exceeds 64 KiB (or the remaining
operation budget), the artifact shows the leading part of its single-file git
patch instead of an explanation only. File header lines stay verbatim, hunks
that fit are kept whole, and the first hunk that does not fit keeps its longest
prefix of whole lines, with its `@@` header recounted for the kept lines (for example
`@@ -0,0 +1,K @@` for an added file, `@@ -1,K +0,0 @@` for a deleted one) and
hunks after it dropped. The artifact keeps the full counts and carries a
truncation explanation with the shown and total diff lines. Only the artifact is
cut: the summary entry keeps the complete patch for `/undo`.
Patches that are not a well-formed single-file git patch, binary evidence and
direct operation evidence (so ACP) keep the explanation-only fallback without a
truncated patch.
The terminal `/artifacts` panel is the one exception to the 256 KiB budget per
turn. It shows one file at a time, so a file there must not lose its diff because
the files before it in the turn used the shared budget (turns of 400-660 KiB of
patch are common): `ChatSessionController/fileArtifactSnapshot()`, which only the
panel reads, maps the turn in progress and the finished turns with the per-file
limit alone (`FileChangeArtifactMapper.artifacts(from:workingDirectory:turnByteLimit:)`
with `noTurnByteLimit`), so each file keeps up to 64 KiB of patch, whole or cut as
above with its truncation explanation. This is runtime-only and changes no
persisted or wire format: `SessionFileArtifactHistory` keeps, beside the turns
mapped with the budget of 256 KiB (`snapshot()`, the badge's
`finishedFileArtifactTurns()`, the artifacts presented live and at the end of the
turn, the history printed without the interactive layout, ACP), a second mapping
of the same finished turns with the per-file limit (`panelSnapshot()`), cleared
with the first. The second mapping costs memory: up to 64 KiB of patch per file
and finished turn kept, in the memory of the session only. The strings of the
patches that fit whole are shared with the first mapping, not copied.
Patch-only evidence is not a complete postimage for reconciliation. ACP uses
existing standard text content for these patches; no persisted or wire fields
are added.

Optional feature packages are not executables distributed beside `zen`. The
installer and `zen --install-features` copy a package to
`~/.zencode/features/<id>/`, generate the same manifest shape used by a local
Builder feature, build its release product there, and enable it only after the
build succeeds. The installer retains its source checkout at
`~/.zencode/source/` (or under `ZENCODE_SUPPORT_DIRECTORY`) when it was
bootstrapped from a temporary URL checkout, so later installs can resolve the
root package; an installer launched from a local checkout continues to use that
checkout. The checkout a binary was compiled from (`#filePath`) is ignored when
it lay in a temporary directory (`PackageRootResolver`), where a sandboxed
command could put a package of its own. Existing user-created Builder packages
keep the same discovery, manifest, and selection contracts.

The task control plane follows the same compatibility rule: `SessionTaskOrchestrator` is the sole mutable owner, task checkpoint schema 1 is written atomically per project/session, and saved-session v4 embeds the checkpoint tree (`SessionCheckpointTree`) alongside the current graph. Schema-1 task graphs may carry additive optional `TaskGraphSavedPlan` metadata: `/plan save` writes a draft graph into a stable project plan-library logical session, preserving the goal and complete plan text beside the existing todo-derived tasks while checkpoints without that field remain decodable. Keeping that library separate from the live chat session lets a logical chat reset delete its own execution checkpoint without deleting explicitly saved plans. `/plan load` requires that no plan is active, reads the library metadata of the oldest saved plan that is not completed into a new unapproved plan, and does not take over previous execution state. `/plan save` may write several draft graphs in one checkpoint commit when the Planner authored a sequence of plans, in sequence order, a plan already in the library keeping its original position; saved sessions keep their current version and may carry an optional ordered list of queued plans beside `activePlan`, so sessions saved earlier still decode. Approval materializes every plan into the current session's graph; a text-only legacy plan receives one stable task rather than an inferred task breakdown. Sessions saved before v4 are not loadable. Backend replacement may rebuild transient model state but must not discard the graph; only a logical session reset deletes its checkpoint. Startup recovery identifies work by the pair `sessionID + graphID`, not by session alone: the selected graph is moved into the current session, which keeps its id, where it must become active/current, and the current session's checkpoint is written before the graph is removed from the old one, so it is never lost (in the terminal this happens before backend creation). A checkpoint's formerly current graph must never replace a different graph explicitly selected by the operator.

`/goal` additionally persists optional `TaskGraphWorkflow` metadata on schema-1
graphs: the immutable original goal (nil only for adopted legacy graphs),
`running` / `awaiting_user` / `blocked` / `completed` control state, an explanatory message,
and a workflow-specific monotonic revision. These are owned and committed only
by `SessionTaskOrchestrator`; frontend reply transcripts remain transient.
Open workflows are retained for recovery even before the first task exists and
after all currently defined tasks complete, including metadata-free legacy graphs.
Completing the last task never finalizes a workflow: the coordinator must verify
the whole objective, then explicitly call `tasks.update` with
`workflow: {state: "completed"}` and the current graph revision. That transaction
atomically marks the workflow and graph completed; only then can recovery pruning
remove its checkpoint and automatic continuation stop for successful completion.
`tasks.update` exposes an exclusive root-coordinator workflow mode requiring
`graphID`, `expectedRevision` from `tasks.list`, and `workflow: {state, message}`;
it rejects task payloads, objective changes, non-current/non-active/non-workflow
graphs, and delegated execution scopes. Both TUI (including Telegram) and ACP
use the graph state to stop on a clarification or genuine blocker, without
parsing explanation text. A plain user reply resumes the same graph and
reinserts its original objective. Resume/rollback compare workflow metadata and
graph incarnation, not task revision, preserving independent child progress;
rollback changes only metadata and advances its token to prevent ABA adoption.
`/goal` keeps a persistent DAG for direct, delegated, or mixed execution and
continues until completion or a genuine blocker; sub-agent tools are optional.
Workflow identity (`isWorkflow`) is separate from delegation policy (the public
`requiresSubAgentExecution` compatibility property is false). Direct work uses
`tasks.update` from `pending` to `in_progress` (creating a coordinator attempt)
and then records its outcome. Successful delegated attempts still require
independent validation regardless of the runtime's completion hint; negative
validation records `failed`, and retry creates a new attempt. The effective
attempt executor determines this policy, not its original task specification.
Workflow lifecycle, ownership, dependency and revision checks remain intact;
explicit completion requires a nonempty graph whose tasks are all `completed`
and whose delegated results have been validated. Manual and plan graphs retain
their derived automatic completion. No task, mutation or delegation grants are
expanded. The runtime checks lifecycle consistency, not semantic goal attainment:
the coordinator is responsible for verifying the original objective before finalizing.
The schema remains 1; `completed` is an additive workflow control-state value.
Existing checkpoints remain readable, and previously terminal graphs are not
silently reopened (their old `running` metadata is not evidence of unfinished work).
Older binaries do not understand the new value in saved finalized snapshots.
Older schema-1 checkpoints without this field still decode. Their unavailable
original objective is explicit rather than inferred from tasks or replayed chat;
the legacy heading protocol remains a compatibility fallback only until first
resume or structured update adopts the graph. This persistence exception is
specific to `/goal`, not unfinished Planner clarification.

`CoordinatorCommandParser` under Agent Core owns shared recognition and transport
routing for `/plan`, `/goal`, and `/review`; `PlanningCommandKernel` owns the
shared planning and workflow semantics consumed by the TUI, Telegram adapter, and
ACP bridge: hidden coordination prompts, Planner identity and output-revision
fencing, reading structured points from the Planner's plan text, and coordinator
history replacement.
Frontends retain only transport-specific presentation and lifecycle adaptation. An
unfinished Planner clarification is deliberately
runtime-only, non-`Codable` state: it survives ordinary turns and agent/profile
reconfiguration in the same live session, but new-session, load/resume,
close, and shutdown boundaries discard it and close its Planner. It is
never inferred from replayed chat, saved sessions, plan-library metadata, or task
checkpoints. ACP additionally fences every completion by session id, epoch,
active prompt id, collection id, and the runner's session-generation token.
History replacement is serialized with runner creation/recreation; teardown
preemptively invalidates its generation. Cancelled or stale command turns roll
back their own history or task-graph mutation before a new incarnation may adopt
it.

The live messages (`AgentSharedChat`) is deliberately transient: the operator, coordinator, and active delegated agent instances share a bounded, in-memory room that is never written to a session snapshot or task checkpoint. The human operator is a trusted, unregistered sender that never occupies a room slot or mailbox, keeping it distinct from the coordinator LLM. The coordinator authorises at most one synthetic turn from the messages at a time, bound to the prompt it consumes, so a message can never open a second concurrent generation. Delivery is priority-based for every recipient with an active turn: its mailbox is reserved for that turn's direct-tool executor, which appends pending messages only to the model-facing result of the next tool call so the recipient replies immediately and then resumes its current work; visible tool output is unchanged. Idle and standby agents drain into their serial work loop normally. If an active turn ends before another tool boundary, the coordinator monitor or agent work-loop re-arm drains the mailbox and starts the ordinary synthetic/queued fallback turn. A *turn message* is the exception, for the running turn of the coordinator alone (`AgentSharedChat+TurnMessages.swift`; see *Live calls* below): it waits beside the mailbox, not in it, so it never starts a turn of its own. The turn reads it with the result of its next tool, together with an instruction that the room does not carry; the room shows it like any message of the operator, and it ends an `agent.wait` of the turn. Its sender takes it back when the turn ends without reading it (`deliverSharedChatMessage(_:instruction:to:rootSessionID:messageID:)` and `takeBackSharedChatMessage(id:rootSessionID:)` of `ChatSessionManagementRuntime`). Every active observer receives each message from the bounded transcript replay (delivery is deduplicated by message id); the live room is surfaced by the terminal TUI, the linked Telegram chat, the macOS app, and ACP; the terminal TUI routes these messages only to its transient `Chat` reader rather than the main transcript, and an observer that falls behind recovers from the transcript on the next poll rather than losing messages; shared-chat messages are never dropped from the terminal event queue. The reader is invisible when closed, whatever the messages it retains — there is no compact dock any more: the count of the unread messages is a badge of the terminal composer, `Chat N` at the right end of the input panel's top border, hidden at zero and `99+` past 99 — shows a `Chat · 0 messages` header when it is open with nothing to read, and its header with the selected message and its navigation hints when it is open with messages; at the minimum heights its counter degrades into the input panel's mode row, and a resize that leaves an open reader without a payload row closes it. The macOS app observes the room of each window through the public observation API of `AgentCoreSessionRunner` (`attachSharedChatObservation(rootSessionID:)` and the calls that resolve what it delivers), as the terminal does: it keeps the messages in its own transient `Chat` reader (visible only while it is open, which only the operator does, never by an arriving message; the count of the unread messages is the badge of the toolbar's Chat button, shown also while the reader is closed; never saved, reset by a new or loaded session), sends the operator's leading `@mentions` to the room at once, also while a turn runs, and runs an auto-trigger as a hidden coordinator turn of the window, claimed only while the window is idle and given back when the turn does not start; while the window's slot is driven from Telegram (`/telegram on` in the window) the window leaves the auto-triggers to the slot's `TelegramChannel`, which relays the room to the linked chat as it does for the terminal. ACP does not observe the room: it only reads its transcript (`AgentCoreSessionRunner.sharedChatTranscriptMessages(rootSessionID:)`) to present each live message once per incarnation as an `agent_message_chunk` (`ACP/Updates/ACPSharedChatPresentation.swift`), so it drains no mailbox and offers no auto-trigger. Readable `@mention` handles are derived from participant display names by an actor-isolated catalogue, routing always resolves back to the stable participant id, aliases are never recycled within a session, and the legacy `@agent-Base64` spelling remains accepted for backward compatibility. No shared-chat state is persisted or restored; `SessionTaskOrchestrator` remains the sole owner of any checkpointed graph state.

Live voice runs on a controller in `Voice/Mode` behind the platform-neutral `VoiceModeController` contract and is coordinated by `VoiceModeSession` (`Voice/Mode/VoiceModeSession.swift`), a public coordinator the TUI uses and a host app can use as well: with a live model, the provider hears the microphone and speaks its answers, through a provider client, a link and a controller of their own (see *Live voice* below). On other models only an explicit `/voice on` creates `TextToSpeechController`, which has no link or microphone. The terminal and active app window pass each completed assistant block (before a tool call or automatic continuation and at turn end) to `VoiceModeSession.readAnswerAloud(_:)`. The reader queues blocks in order and clears pending speech on interruption. While the detail of one sub-agent is open (the terminal's `/subagent` detail, or the sub-agent's tab in the active app window), the main chat's blocks are not passed to the reader; instead, the new completed answer blocks of that sub-agent's transcript are passed, in the order they were written. Opening the detail does not read the answers already in its transcript, and messages skipped while another view was shown are never read later. Switching to another sub-agent or leaving the detail clears pending speech, and the main chat's blocks are passed again only from then on. Reasoning and tool output are not passed. The reader uses `AsyncProcessRunner` with the text on stdin (`say` on macOS, `espeak-ng` or `espeak` on Linux/WSL). `VoiceModeSessionState.isTextToSpeech` distinguishes it from a listening microphone. A live model or host switch stops the reader, without changing any live voice opt-out. Voice is independent of the active agent: `/voice on|off|pause|resume` (bare `/voice` toggles pause/resume) controls it, and its state belongs to the channel's `VoiceModeSession`, never persisted. Live voice turns are ordinary session history and persist like typed turns; microphone audio and the provider's spoken answers are never persisted. The voice language of Telegram voice-message transcription is not a setting: `VoiceLanguage` (`Voice/VoiceLanguage.swift`) resolves the response language, else the system language, else English. The `voice` object of `settings.json` has a single field, `enabled` (`AgentVoiceSettingsManifest(enabled:)`), which turns on Telegram voice-message transcription and is stored only while Telegram is enabled and Voice messages is enabled in the Telegram section of the setup. The keys of earlier versions `voice.macOSVoiceIdentifier`, `voice.sendMode`, `voice.sendKeyword` and `voice.utteranceSilenceSeconds` are retired the way `voice.language` (a fixed `"it"` that Telegram setup once wrote and that overrode the response language) and `voice.maximumSpokenCharacters` (2.4.0) already were: they are ignored when decoding, whatever their type or value, and no longer encoded, so they disappear on the next save; the settings version does not change, and versions that still read them fall back to their own default.

`VoiceModeController` is an actor with `isActive`, `isPaused`, `isSpeaking`, `start()`, `stop()`, `interruptPlayback()` and `setPaused(_:)`. A controller reports through `VoiceModeCallbacks`, which only the session builds: `systemMessage`, `failureMessage`, `speakingChanged`, `listeningChanged` and `autoPaused`. `VoiceModeControllerCreation` is what a factory returns: `.ready` with the controller, or `.unavailable` with the text to show. `VoiceModeSession` holds what is the same in every channel: the `/voice` and `/live` commands (`VoiceModeCommand`, run by `handleCommand(_:)`) with their texts and the lifetime of one controller for both (created on the link the host attaches, by the platform's live controller or by the `RealtimeControllerFactory` that `init(makeRealtimeController:)` injects in tests, and started without awaiting `start()`), `Esc` (`interruptPlayback()`), and the following of the host's model (see *Live voice* below). What only a channel knows is behind `VoiceModeSessionHost`: its texts (`voiceModeShowSystemMessage(_:)` and `voiceModeShowFailureMessage(_:)`), the lifecycle (`voiceModeDidStart()` and `voiceModeDidStop()`), the chat session and the live voice of its model (see *Live voice* below) and, `nonisolated`, `voiceModeDeliverSpeakingChanged(_:)`. The session's state (`VoiceModeSessionState`: on, paused, speaking, starting, text-to-speech, live call) is published through `stateUpdates()`. One session serves one microphone and its host can change at runtime: `setHost(_:followingSessionModel:)` and `targetDidChange()` have the semantics of the terminal's rebind (the spoken answer stops), and `setHost` also follows the model of the new host unless the caller passes `followingSessionModel: false` (see *Live voice* below). The session is `@ChatSessionActor`; the host's isolated requirements run there, while its `nonisolated` one is called from the controller's own context through a `Mutex`-protected relay (the current host, held weakly, and the controller), never through the chat actor, because the end of a spoken answer is reported from inside calls the channel awaits. The host puts the speaking change into its serialized context and hands it back to `speakingChanged(_:)`, so the session never waits there for room. The TUI is the host through `TerminalVoiceModeHost` (`TUI/Chat/Voice/TerminalChat+Voice.swift`): a speaking change reaches the interactive reader at once and the panel loop's `TerminalChatEventQueue` by `offer`, retried with backpressure only from a task of its own, and the loop's single consumer drives the session in FIFO order; `/voice on` outside the loop shows `ZenCODE: /voice is available only in the interactive terminal.` without creating a controller, and so do `/live on` and a bare `/live`, naming `/live`.

The session's state (`VoiceModeSessionState`) is computed in one place from what the session knows of its controller: `isStarting` holds from `/voice on` until `start()` returns and whenever the controller last reported, through `VoiceModeCallbacks.listeningChanged`, that it does not hear the microphone (never while paused or while an answer plays). The callbacks of each controller carry a generation, so what a replaced controller still reports changes nothing. A controller found inactive (it failed on its own) is forgotten once: the state is off and the host is told `voiceModeDidStop()`, without stopping the controller again. A controller that pauses itself (live voice after its inactivity pause, 5 minutes by default) reports it through `VoiceModeCallbacks.autoPaused`: the session marks the state paused and shows the reason, and neither stops anything nor leaves an opt-out; `resume()` (the same path as `/voice resume`) listens again, and a report of a replaced controller, or of one resumed meanwhile, changes nothing. The terminal shows the state in its status bar first, after the full-access dot (`TerminalStatusBar.voiceStatusFragment`, which receives the `StatusLineVoiceIndicator` that the shared `StatusLine` model derives from the `VoiceModeSessionState`, not the whole state): `🎤` while it listens, `🎙️` while it starts and does not hear the microphone yet, the barred microphone `🎤⃠` while it is paused, and `🔊` while an answer plays, which wins over the pause; the input panel's mode text names the same state (`voice on`, `voice starting`, `voice paused`, `voice reading`, and during a `/live` call `live on`, `live starting`, `live paused`, `live speaking`), both fed by `stateUpdates()` for the life of the panel loop. The app shows the same states in its status bar as SF Symbols (`mic.fill`, `mic`, `mic.slash`, `waveform`).

On macOS, `VoiceAudioDevice` (`Voice/Mode/VoiceAudioIO.swift`) is the base of `MacRealtimeVoiceAudio`: capture and playback share one `AVAudioEngine` whose I/O nodes run in system voice-processing mode for echo cancellation, so what the provider speaks does not come back through the microphone. It reports whether voice processing is active, and starts the engine once more without it when the current output cannot run it. On a device without echo cancellation, `VoiceAudioDevice.setCaptureEnabled(_:)` drops the microphone's samples while an answer plays, without stopping capture or playback, which share the engine. The engine stops itself when the audio hardware changes: `VoiceAudioDevice` observes `AVAudioEngineConfigurationChange` and never plays on a stopped engine, and `MacRealtimeVoiceAudio`, once a burst of notifications settles (`VoiceChangeSettler`, `Voice/Mode/VoiceAudioChangePolicy.swift`) and only when the engine did stop, drops the playback, starts the device again, which installs the capture tap for the new input format, and goes on listening; `VoiceAudioRestartPolicy` fails live voice after three restarts in a row that leave the engine stopped. `/voice pause` stops the device, which closes the microphone, and resuming starts it again. `VoiceAudioDevice.requestMicrophoneAccess()` asks for the microphone permission; a denial fails the start with `Microphone access is not granted for live voice.` and the way to allow it. On Linux and WSL the audio goes through `ProcessRealtimeVoiceAudio` (see *Live voice* below).

The per-turn instruction is a generic channel `AgentTurnInstructionContext.currentTurnInstruction` (`Agent/Runtime/Configuration`), a task-local that the runtime transports without reading it, mirroring the memory block of `MemoryTurnContext`. `AgentCoreSessionRunner.sendPrompt(..., turnInstruction:)` binds it only around the single `backend.sendPrompt` call, and `RemoteGenerationClient.applyingCurrentTurnMemory(to:block:instruction:)` appends it, after the `<project-memory>` block, to the outgoing copy of the prompt it was bound for: `RemoteGenerationClient.recordingTurnAddition(on:block:instruction:)` records the added text on that prompt's user message when the prompt enters the session, so later requests of the live session resend the prompt together with it, and the last user message still receives the current text in its outgoing copy only, unless that text is already its recorded addition (the case of the prompt of the running turn; the rule serves a mid-turn compaction that removed that prompt). The text travels next to the content in `AgentRuntimeMessage.turnAddition`, so snapshots, saved sessions and sessions rebuilt from history keep it (a saved session without the spoken context of a request by voice, see *Live calls* below); the field is optional and additive (the saved-session version is unchanged and earlier files decode without it), and the message content, the transcript, the checkpoint tree and the session cache key never see it. With neither a block nor an instruction the request stays byte-identical. Delegated sub-agent turns and the memory proposal bind `nil` and so never receive it, and ACP passes none. Its one caller is `ChatSessionController.runTurn(_:)`, which binds the channel's instruction (`ChatTurnRequest.turnInstructionProvider`, set by no channel), then that of a request by voice (`ChatTurnRequest.spokenRequest`, on the first request of the turn only), then the active plan's progress when the channel asks for it and it changed (see the public Chat API above); the progress stays with the prompt it went out with and is resent with it. A Claude round with neither text nor a tool call (Anthropic subscription and Anthropic Messages API) does not end the turn, unless its stop reason is definitive: the client records a continuation in `AgentRuntimeMessage.turnAddition`, on the last prompt or tool result, asks again at most three times in a row, and never removes the text, because the thinking blocks of Claude 5.x are bound to the exact conversation before them. A `refusal` is never continued: its response, tool calls included, stays out of the history.

**Live voice.** A live model is one whose provider and model ID `RealtimeModelRegistry` (`Remote/Realtime`) recognizes (the rules and the supported providers are in [voice.md](voice.md#live-voice)): the provider then hears the microphone and speaks by itself over a WebSocket. `AgentRemoteBackendFactory` routes a match to `RealtimeGenerationClient`, a `LeasedSessionRuntimeBackend` like the other remote clients, ahead of the protocol-specific ones, and refuses a sub-agent backend that would be live with `AgentCoreBackendError.realtimeDelegationUnsupported`. A screen share (`macos.screen`, see *Provider Boundary*) reaches a live model through the `screenFrameDelivery` of its provider entry in `RealtimeModelRegistry`, which `RealtimeGenerationClient+ScreenFrames.swift` applies: `.videoStream` for Gemini Live (`realtimeInput.video`, at most one frame per second, only while the connection is in use, a new frame before each written prompt, and the last one sent again once after a reconnection or resumption), `.imageItems` for OpenAI Realtime (one `input_image` item at a time, each new frame replacing the previous one, and the last one deleted when the share ends; before a prompt or a text or voice tool continuation, a pending deletion is queued as a control message ahead of `response.create` even under audio backpressure; a provider that rejects images leaves the session without frames), and `.unsupported`, the default, for xAI and custom endpoints, which refuse the start. The client's connection instructions are the system prompt, the dynamic context, and a spoken-style instruction (`voiceStyleInstruction`). Between the last two go, when the session has active tools, `RealtimeGenerationClient.liveToolUseInstruction`, which tells the model to call a tool in the same turn instead of ending the turn by announcing it, and, when the active tool descriptors include `agent.create` (the canonical name, not the wire name), `RealtimeGenerationClient.liveDelegationInstruction`, which says that every agent the live model creates needs a profile with a text-model binding. The text takes part in the `ConnectionFingerprint` like the rest of the instructions. The API key travels only in the upgrade headers, never in the URL, and the socket is opened through `RemoteTransportCore`, like every remote transport. The wire is a `RealtimeDialect` over a `RealtimeConnection`: `GeminiLiveDialect`, and `OpenAIRealtimeDialect` in its OpenAI and xAI styles, which also serves custom endpoints. The voice, and on a custom endpoint the input transcription model, are settings of the model: `AgentRemoteBackendFactory` applies the additive optional `realtimeVoice` and `realtimeInputTranscriptionModel` of the model's `AgentGenerationParameterOverrides` (`generation.overrides` in `settings.json`) to the match with `RealtimeModelMatch.applying(_:)`, a blank or absent value keeping the provider entry's default, and `zen --setup` > Providers and models edits them from the voices each `RealtimeProviderEntry` lists, and shows the page its `voicesPreviewURL` names, where the provider's voices can be heard, before the voice menu. The same overrides and setup step carry two timings: `realtimeResponseDelaySeconds` (0.2 to 10) is the silence after which the provider answers, taken by default from the entry's `responseDelaySeconds` (1 s for Gemini, 0.7 s for OpenAI and custom endpoints; `nil` for xAI, which documents no such setting, so none is asked or sent) and sent as `silenceDurationMs` by `GeminiLiveDialect` and `silence_duration_ms` by the OpenAI style; `realtimeIdlePauseMinutes` (0 to 1440, 0 never) is the inactivity pause, 5 minutes by default, that the match hands to `RealtimeVoiceLink.idlePause`. A dialect builds the session configuration, the tool declarations and results, the cancellation of a response and the truncation of an answer at the point it was heard (`conversation.item.truncate`; Gemini Live has neither message and keeps only what it had already sent), and parses the provider's events into provider-neutral `RealtimeServerEvent`s. A dialect also maps the session's thinking selection to its wire level with `RealtimeDialect.thinkingLevel(for:)`, `nil` by default, so only `GeminiLiveDialect` sends one: `low`, `medium` and `high` (`xhigh` and above as `high`) become `thinkingConfig.thinkingLevel` LOW, MEDIUM or HIGH with `includeThoughts`, and then every function is declared `NON_BLOCKING`, while `off`, `enabled` and `minimal` send no `thinkingConfig` and declare every function `BLOCKING`. The level is part of the client's `ConnectionFingerprint` with the instructions and the tools, so a `/think` change that alters it opens a new session, without the resumption handle and with the history as a summary, and `updateSessionOptions` realigns an open voice link. A tool selection keeps that link too. While it is open, `ChatSessionController+ToolSelection.swift` updates the session in place instead of rebuilding it, which would close the link, and `AgentCoreBackend.updateSessionOptions` also hands the live client the new dynamic context (which memory, sub-agents, and the project's agents change), instead of creating a session on it as on the other backends. The client opens a new connection when the instructions or the tools changed. A thinking Gemini model ends each intermediate utterance with `turnComplete` and `interactionStatus` `IN_PROGRESS`, which the parser reports as `RealtimeServerEvent.utteranceComplete`: the response stays active (`responseActive`) until the final `turnComplete`, so a written prompt waits for the interaction as for a voice answer and a `goAway` retires the socket only after it; a written turn goes on until that `turnComplete`, starting the next utterance after a blank line, and a voice turn stays open (`responseEnded(toolsPending: true)`, with the same separation in the conversation stream) while the link ends its playback turn. The reasoning summaries (`thought` parts) become `RealtimeServerEvent.thought`, emitted as `DirectAgentEvent.thought` in a written turn and as `RealtimeVoiceConversationEvent.assistantThought` in a voice turn, which `ChatSessionController+RealtimeVoice` presents and records as the thinking of a typed turn; they never join the answer or the runtime history. The OpenAI dialect answers the first of `session.created` and `conversation.created` with the session configuration, since xAI documents the second as its first message. A tool result reaches the model cut to 16,000 characters, as text, also when it is JSON. A WebSocket that the provider closes with code 1011 and a reason naming depleted credits, quota or billing (Gemini Live ends the session this way right after the setup when the prepaid balance runs out) fails with the `quota` cause instead of `server_error`, so the user is told to check the plan and billing: `RealtimeFrameAssembler.closeFailure(code:reason:)` only matches the reason against a fixed list of tokens, and the reason, like any provider text, is never kept or shown. The rule belongs to the connection, so it applies to every live provider, not only to Gemini. It has a trade-off: the reason is free text, and unlike the `error` message of Gemini Live, whose code tells a rate limit (`RESOURCE_EXHAUSTED` with code 429, the `rate_limited` cause, "wait a moment") from a depleted quota, a close frame carries no code. A rate limit that ends in a 1011 close with a text naming the quota, such as the standard text of a Gemini 429, is therefore reported as `quota` as well, and the user is told to check the plan and billing instead of to wait. Neither cause is a recoverable drop, so a reconnection behaves the same and only the message differs, which is still closer to the cause than `server_error`. The provider is always configured to answer with audio, so a written prompt (typed in the terminal, or from ACP, Telegram and `zen -p`) runs on the same client and its text is the transcription of a spoken answer, whose audio goes to the voice link when one is attached and is dropped otherwise. A written prompt waits up to 30 s for a voice response in progress, then fails with `RealtimeGenerationClientError.voiceResponseInProgress`.

`RealtimeVoiceLink` (`Voice/Realtime`, public) is the provider-neutral seam between that client and whatever hears and presents the voice. Microphone PCM16 (mono, 24 kHz) goes in through `sendAudio(_:)` and `endAudioStream()`, and the package-visible `playbackWasCut(_:)` tells the provider how much of an answer was heard; two streams come out: `events` (ready, audio, interrupted, turn complete, the user speaking, and the closing with its reason; it keeps the newest 512 events when backlogged) and `conversation` (the transcript, the reasoning and the tool events, in order and never dropped). `RealtimeGenerationClient.attachVoice(sessionID:authorizationTurnID:onToolWillExecute:)` creates the link, at most one per session: attaching again closes the previous one as detached, and a session that is closed or replaced, or a backend that shuts down, closes it with `sessionEnded`. Its `id` is the authorization turn ID of the voice tool calls. `AgentCoreSessionRunner.attachRealtimeVoice(configuration:authorizeTool:onToolWillExecute:)` (`Agent/Core/Coordinator/SessionRunner`, the implementation of `ChatSessionManagementRuntime.attachRealtimeVoice(configuration:authorizeTool:onToolWillExecute:)`) prepares the session as a prompt turn does, under the session turn lease, registers the channel's consent handler under that ID in the authorization router and clears it when the link closes; a gated voice call without a handler fails closed, like a turn without one. `onToolWillExecute` is awaited with each voice tool call before it runs, as the hook of the same name is for a typed turn. A runtime that does not implement the attachment answers `nil` to `attachRealtimeVoice(configuration:authorizeTool:onToolWillExecute:)` and `false` to `supportsRealtimeVoice(configuration:)` through their defaults.

The live client records a written turn in the shape of `AgentCorePromptTurnRecorder`: the text and the calls of each round of tools, one message per result, and the final text, never the reasoning; a call that did not run is answered as the other clients answer it. The provider holds the conversation of a live session, so while the client holds that session the runner takes its snapshot as authoritative at the end of a turn and never rebuilds the session from the recorded turn, which would end the conversation and close the link. A prompt that was never sent (a voice answer was still running, or it has an attachment) stays in the chat transcript but not in the runtime history. A voice turn records only its transcript.

The dependencies run one way. `Remote/Realtime` depends on the Agent runtime contracts (`AgentRuntimeConfiguration`, `DirectToolExecutor`, `LeasedSessionRuntimeBackend`) and, of the voice domain, only on the link (`RealtimeVoiceLink`, its events and `RealtimeVoicePlaybackCut`); it reaches no controller, no audio device and nothing of `Chat`. `Voice/Realtime` holds the link, the PCM16 helpers and the playback position, and the audio devices behind `RealtimeVoiceAudio`: `MacRealtimeVoiceAudio`, on `VoiceAudioDevice` (`Voice/Mode/VoiceAudioIO.swift`) with echo cancellation, and `ProcessRealtimeVoiceAudio`, over `parec` and `pacat` or `arecord` and `aplay`, found only in `/usr/bin`, `/bin` and `/usr/local/bin`, through `VoiceAudioStreamProcess`; it knows no provider and no dialect. `Voice/Mode/RealtimeVoiceModeController` is the `VoiceModeController` of live voice: it forwards the capture to the link, plays what the link delivers, suspends the capture during the playback when there is no echo cancellation, cuts the playback when the user speaks over it or `Esc` stops it and tells the link how much was heard, lets the queued audio finish after a reconnection in the middle of an answer, and pauses itself after the link's inactivity pause (`RealtimeVoiceLink.idlePause`, 5 minutes by default, `nil` never) without speech, answers or tools (`VoiceModeCallbacks.autoPaused`): the audio device is released and the microphone stream ends, but the link stays open, so the tools of the live model and the agents they run are not interrupted, and `VoiceModeSession.resume()` (`/voice resume`) hears the provider again. `Chat` depends on `Voice/Realtime` for the link alone (`ChatSessionManagementRuntime` and `ChatSessionController+RealtimeVoice` use it), never on `Voice/Mode`, a controller or `VoiceModeSession`; `Voice/Mode` depends on `Chat` (the chat actor and the command registry), as before, and neither `Voice/Mode` nor `Voice/Realtime` depends on the live client of `Remote/Realtime`.

`VoiceModeSession` follows the model of its host in one place, `followSessionModel(sessionChanged:)`. A live model starts the live controller on the link that `VoiceModeSessionHost.voiceModeAttachRealtimeVoice()` attaches (the session owns the link from then on, and the controller closes it when it stops); a model that is no longer live stops the live controller with `Voice: live voice stopped; the selected model is not a live model.`, and any other model starts nothing; `sessionChanged` replaces a live controller with one attached to the new session; calls that arrive while one runs are coalesced into one more pass, so two controllers never start. A channel answers `voiceModeChatSession()`, `nil` by default: a live call is about that session, and three live voice requirements take their defaults from it: `voiceModeUsesRealtimeModel()` (`false` without a session), `voiceModeAttachRealtimeVoice()` and `voiceModeModelIdentifier()` (`nil` without one). The terminal follows the model when its panel loop starts and in the steps of its `ChatSessionChannelHooks` (preload, new session, saved-session load); the app, with one `VoiceModeSession` for all its sessions (`ZenAppVoice`, in `Sources/ZenApp/Sources/ZenAppSession`), when the active session reports a model preload or another session, and when a session becomes active through `setHost(_:followingSessionModel:)`, which follows the model of the new host whichever session it leaves, whether the model was loaded before or after it became active (a live controller belongs to the model of its host, so `setHost` stops it first). The caller of a `/voice` or `/live` line passes `followingSessionModel: false`, so that the switch to a window that was not active does not start a live voice that the line is about to decide on; `/live` turning on in a session with a live model follows it. Following never starts live voice against the user: `/voice off` (also when live voice is off already) and a controller that stops on its own, by an error, leave an opt-out that remembers `voiceModeModelIdentifier()`; only `/voice on` or the selection of a different live model ends it, a model that is not live in between neither starts anything nor ends it, and a model the host cannot name never ends it. The opt-out is transient, like live voice. The app makes one exception to following the session on screen: while voice is on with a live model on a session that has the `sessions.*` tools, or a `/live` call is on, `ZenAppVoice` leaves the host there when the window shows another session (`isKept(from:)`). `/voice on`, `/live on`, and a bare `/live` in another session move it; the other `/voice` and `/live` lines act on that host and show their texts in the session that ran them. It ends when voice goes off or the session closes, and live voice also when the session loses the tools.

A voice turn is presented as a chat turn without being a turn that a channel runs. `ChatSessionController+RealtimeVoice` attaches the link (`attachRealtimeVoice()`, public beside `usesRealtimeVoiceModel()`) and reads its `conversation` stream in order, on one serial queue that the lifecycle boundaries share. The first event of a voice turn opens a `ChatRealtimeVoiceTurn`, which does what a typed turn does at its start: the worktree check (`TurnFileChangeCoordinator.prepareForTurn()`), the artifact turn, a `ChatTranscriptTurn` (a blank transcript adds no user message) and a `ChatTurnContext`, which has no turn token, since a token would fence a running command or a typed turn; the voice turn is fenced by its session ID and its own identity instead. Each voice tool call is held in the link's `onToolWillExecute` until the controller processed its start (`ChatRealtimeVoiceToolGate`), so the baseline of the files the call may change is taken, in the voice turn the call belongs to, before it runs; a gate that closes (link closed, detached or replaced) opens every waiting call. The presenter receives `turnWillStart(_:)` with a `ChatTurnRequest` whose `isLiveVoice` is true (the state reducer adds no user message for a blank transcript), the transcript and the tool calls through the usual presenter calls, and the end of the turn in the order of a typed one: outcome, completed plan, final response, summary. A typed turn hands its completed plan and its file-change summary to the channel in its `ChatTurnResult`, which a voice turn does not have, so `ChatSessionPresenter` has two more requirements, each with a no-op default: `presentLiveVoiceCompletedPlan(_:)`, once, before the final response, and `presentLiveVoiceFileChangeSummary(_:)`, right after `presentFileChangeSummary(_:)` with the same summary. A channel that writes the summary from the result does not render `presentFileChangeSummary(_:)`, so it renders the second call to write it once. The terminal writes the `Plan status` table and the `Summary` as a typed turn does; the app renders neither call, since its reducer already shows the summary and it has no `Plan status` table, for typed turns either. The tool calls publish the live file artifacts and update the active plan and the task graph as a typed turn's do, and the summary and the artifacts are the ones `/undo`, `/changes` and `/artifacts` read. The transcript of the turn joins the session transcript, which the saved session and its checkpoint tree are built from, and, since the live client writes the voice turns into the runtime history itself and no `.sessionSnapshot` follows, the controller reads the snapshot back, so that a session recreated from its history (an agent or model switch) keeps them. A typed turn that starts finishes an open voice turn first, a voice event that arrives while a typed turn runs is dropped, and a new, loaded or replaced session invalidates the presentation: the dropped turn writes nothing to the new session, and `ChatSlotPresenter.discardLiveVoiceTurn()` keeps a channel that takes the slot over from being offered it. A known limit: a voice turn without a phrase of the user has no user message, so a saved session that is loaded shows it merged with the previous turn.

**Live calls.** `Voice/LiveCall` is `/live` (see [live.md](live.md)): a conversation with GPT-Live about a chat session whose model is not live. `LiveCallController` is a `VoiceModeController` that the same `VoiceModeSession` runs instead of a voice one, so there is one coordinator for one microphone: starting `/voice` or `/live` stops the other, once it released the microphone. `VoiceModeSession+LiveCall` starts a call on command only, on the session of `voiceModeChatSession()`; when the host shows another one it opens a new call, paused if it was; a live model ends the call, without an opt-out.

A call has two parts. Its media (`LiveCallMedia`: microphone, voice, screen video, over WebRTC) run in the process of the feature that offers the `live.call` service, never in `zen`, with a process per call, which is what surely releases the microphone. The runtime holds its signaling (`LiveCallSignaling`, an HTTPS request with the ChatGPT account of the project, on a route that is not a public API) and its control channel (`LiveCallSideband`, a WebSocket). A new call gets its instructions and the latest messages of the chat, declares client delegation, and is then told whether it has video; each delegation is a request for the session. While it is open, the controller reads the session once a second: whether Telegram drives it, and the screen it shares (`ChatSessionManagementRuntime.sharedScreen(sessionID:)`, a `LiveCallScreen`, only of a share its feature confirmed). It holds the session weakly, and a session that another one replaced in its slot ends the call. A server that refuses video is not offered it again until the process ends. Neither the audio nor the transcripts of a call are saved or logged.

**Requests by voice.** A delegation becomes a `ChatSpokenRequest` (`Chat/Contracts/ChatSpokenRequest.swift`): what the model delegated, or the last words of the user when that is blank, and a turn instruction with what was said since the request before it. `VoiceModeSession+LiveCall` checks that the host still shows the session of the call and calls `ChatSessionController.submitSpokenRequest(_:enqueue:)` (`+SpokenRequests.swift`), which returns without waiting for the work. It refuses while Telegram drives the slot. A running turn takes the text as a turn message (`ChatRunningTurn` keeps what it was handed). Otherwise the request is refused while `/plan approve` waits for its Goal (`spokenRequestRefusal()`), and else goes to the queue of the channel (`VoiceModeSessionHost.voiceModeSubmit(_:)`). When the model of the turn ends, what it did not read is taken back and queued, or refused if the user stopped the turn. The channels queue it as a prompt of its own origin: `TerminalPromptOrigin.live` in the panel loop, and `ZenLineOrigin.live` through `ZenWindowSession.submit(_:origin:)`, which the line of a guide takes too. Its text is never read as a command or for `@mentions`; it may answer a pending reply (`pendingReplyAction(for:)`), and never gives the Goal that approves a plan. Neither a pause nor the end of the call stops what was asked.

**What the call hears of the session.** `LiveCallSessionObserver` is a `ChatSessionObserver`, and an observer of `ChatToolConsentAuthorizer`, which tells it the name of a tool, and nothing else, right before the operator is asked about it. It reports `LiveCallSessionEvent`s, of every turn but the live voice ones: a turn started, its whole text blocks, its final answer, the messages of an agent to the operator, a consent that waits, how the turn ended, and a request that was not read. The observer returns at once, so turns and consents never wait for the call. Requests and events go through one FIFO of the controller, which tells the model about them in texts of at most 4,000 bytes, without fenced blocks of code (`LiveCallController+Requests.swift` and `+Texts.swift`). While the user paused the call nothing is told; while it opens again, what has to be said waits for the next one. The call does not pause itself while a turn runs.

**Spoken context.** The turn instruction of a request holds words of the call, so `AgentSpokenContext` marks it. It travels in `AgentRuntimeMessage.turnAddition`, on the prompt or, for a turn message, on the tool result, so that the model reads it again with later requests of the session; `TerminalSavedSession` builds its history without it (`withoutSpokenContext`). The request itself is saved, like a typed prompt or a live message. A compaction summary keeps the text of a turn message, not its instruction.

Telegram voice-message transcription (`AgentVoiceTranscriptionService`) is switched by Telegram setup on every platform, through `voice.enabled`: Remote control enables it when Telegram is turned on now and keeps the choice when Telegram was already on, **Voice messages** turns it on or off while Telegram is on, and with Telegram off it is absent (`ZenCODESetupRunner.voiceSettings(for:voiceEnabled:)`). While it is off, a voice note in the paired chat gets `AgentVoiceTranscriptionError.notEnabledMessage`, `Voice-message transcription is off. Run zen --setup, open Telegram remote control and enable Voice messages.` macOS transcribes the downloaded file on the Mac with `SpeechAnalyzer`: `AppleSpeechModel` (`Voice/AppleSpeechRecognition.swift`) picks `SpeechTranscriber` when it supports the language, else the framework's other transcriber, and installs the missing model assets through `AssetInventory` on first use, in the resolved voice language; Telegram setup on macOS only writes, before its menu, that nothing is to be downloaded. Linux uses `SherpaOnnxFileTranscriber` (`Voice/SherpaOnnx`) over files installed from the Telegram section of `zen --setup`: `SherpaOnnxVoiceInstallation.transcriptionPaths()` requires the programs, the recognizer and the voice activity detector, but no Piper voice, and a voice that an earlier version downloaded is never read. The requirement is checked per asset by `SherpaOnnxVoiceInstallation.condition(of:)` (`isUsable(_:)` is its "installed and usable" form): the runtime is usable when its folder exists and `bin/<fileRecognizerProgramName>` is executable, the recognizer when its folder exists and holds the encoder, the decoder, the joiner and `tokens.txt`, the voice activity detector when its file exists; `transcriptionPaths()` is built on the same check, so its results (`.notInstalled` when an asset is missing, else `.unexpectedLayout(fileName)` for the runtime and then for the recognizer) do not change. `SherpaOnnxVoiceInstaller.installTranscriptionAssets` downloads only the assets that `SherpaOnnxVoiceInstallation.transcriptionAssetsToDownload()` returns, out of those three: the missing ones and the installed ones that are not usable (`nil` where this architecture has no prebuilt programs), about 516 MB from scratch, from the sherpa-onnx GitHub releases pinned in `Voice/SherpaOnnx` by URL, size and SHA-256 (a newer upstream file requires a ZenCODE release): the system `tar` and `bzip2` are checked before anything is downloaded (`SherpaOnnxVoiceInstallError.missingTool`), each file is streamed into `<support directory>/voice/.staging`, verified, unpacked and moved into place (`install(_:)` replaces an existing copy, which is how a damaged asset is repaired), so an installed asset is always complete. `SherpaOnnxVoiceInstaller.removeUnusedFiles()` deletes from `<support directory>/voice` every top-level entry that is not `.staging` and not the `installedName` of an asset of `SherpaOnnxVoiceCatalog.transcriptionAssets()` (the Piper voices and other files of earlier versions), with `removeItem`, which removes a symbolic link itself and never follows it out of the folder, returns whether it removed anything and does nothing where `transcriptionAssets()` is `nil`; `SherpaOnnxVoiceInstallation.hasUnusedFiles` tells whether such entries exist, and `removeAll()` deletes the whole folder. The Telegram menu of the setup (`ZenCODESetupRunner.configureTelegramMenu(in:offersVoiceMessageFiles:…)`, a menu on macOS and on Linux, shown again after each action: Remote control, Voice messages and, on Linux only, Download voice-message files; there is no Back item, and `Esc` leaves the section and keeps what Remote control and Voice messages staged) stages only Telegram and `voice.enabled`: **Voice messages** (Enabled or Disabled, `configureTelegramVoiceMessages`) writes `Enable Remote control first: …` and changes nothing while Telegram is off, `Esc` inside Remote control, Voice messages or the download confirmation returns to the menu with nothing changed, and the download acts immediately and is not part of the settings that the setup stages; the introduction of the Linux section says `The files are removed when setup finishes with Voice messages disabled.` before the state line. The main menu shows the section's state, `enabled · voice messages enabled`, `enabled · voice messages disabled` or `disabled` (`telegramSetupDetail`), with the state of the files after it on Linux (`installed`; `incomplete download` when at least one of the three transcription assets, `SherpaOnnxVoiceCatalog.transcriptionAssets()`, is installed but `transcriptionPaths()` fails, which `SherpaOnnxVoiceInstallation.hasInstalledTranscriptionAssets` tells, so a damaged asset is `incomplete download` too; `not installed` otherwise, also with only Piper voices of earlier versions in the folder). The detail of **Download voice-message files** is `not available on this processor architecture` where `transcriptionAssetsToDownload()` is `nil`, `<N> MB to download` for the assets it returns (missing or damaged), `installed` when there is nothing to download, and `installed · files of earlier versions to remove` when there is nothing to download but `hasUnusedFiles`. Choosing it first runs `removeUnusedFiles()`, before anything else: even when there is nothing to download and even when the confirmation gets a no, and when it removed something it writes `Removed the voices and files of earlier versions that are no longer used.`; with nothing to download it then says `Voice-message files are already installed.`, otherwise it asks `Download <N> MB to transcribe Telegram voice messages?`, and a damaged asset that is confirmed is downloaded again. There is no menu item to remove the files: `ZenCODESetupRunner.removeVoiceMessageFilesIfVoiceMessagesAreDisabled(in:installation:write:)` is called by the `.write` branch of the setup after `ensureRequiredFiles` and `printResult` (so a cancelled setup never reaches it), and when the final manifest does not enable voice-message transcription (`manifest.voice?.isConfigured != true`: Telegram off, where `voice` is absent, or Voice messages disabled) and the folder holds anything (`SherpaOnnxVoiceInstallation.hasContents`) it calls `removeAll()` and writes `Voice-message files removed: voice messages are disabled.`, or `Voice-message files could not be removed: <error>` and setup goes on. It holds on every platform (on macOS the folder is normally absent) and at every setup that completes with voice messages off, not only when they go from on to off, so the files of the removed dictation are cleared too. The final summary says `Voice-message transcription: disabled`, `enabled`, or, only on Linux without the files, `enabled, files not installed`. `<support directory>/voice/` holds only re-downloadable programs and models: a Data management export skips it, and an import, which replaces the whole support directory, removes it. The decoders are resolved from the fixed directories `/usr/bin`, `/bin` and `/usr/local/bin`, independently of `PATH`: for Ogg Opus `opusdec`, with `ffmpeg` as the fallback when both are installed; for any other format `ffmpeg` alone. When `opusdec` fails (non-zero exit, launch error or no output file) its partial output is removed and `ffmpeg` decodes the same input; a cancelled decoder is never retried, and when both fail a single `decodingFailed` error names `opusdec` and carries both reasons. It writes a 16 kHz mono 16-bit WAV into a private `0700` temporary directory that is removed on every exit path. `sherpa-onnx-vad-with-offline-asr` (Silero VAD, Parakeet TDT 0.6B v3, `--model-type=nemo_transducer`) prints one `<start> -- <end>: <text>` line per segment on stdout, and the segments are joined. Both programs run off the cooperative pool with bounded stdout and a stderr tail for diagnostics; cancelling the transcription task sends SIGTERM, then SIGKILL after a short grace, because children can inherit the terminal's ignored SIGTERM. Missing files, a missing decoder and program failures surface as operator-facing errors on the terminal and in the linked chat. Nothing is linked into ZenCODE and the SwiftPM graph is unchanged.

Telegram uses one `TerminalTelegramBotDispatcher` per `ChatSessionHost`,
shared by the control services of its slots' channels, as the exclusive owner
of long polling and offset persistence, with one long poll per bot (an app
activates Telegram on one host per process: a second host on the same bot would
poll it twice, and the Bot API would answer HTTP 409). It broadcasts raw
updates to active control services before those services apply their room ACL,
so no session can acknowledge and discard another session's traffic. Ingress is
resolved only by `TerminalTelegramSessionRouter`; the resulting lease includes
the ACL route generation and a separate effective forum topic. That lease is
carried through queue admission, generation cancellation, route-scoped
permission state, drafts/cards and final egress, with validation before every
route-scoped turn side effect. Chat-wide fallback ACLs therefore do not collapse forum
topics. Stop is an awaited barrier for poll subscription, presence, rate state,
consents and temporary files. Outbound consent captures SHA-256 at offer time
and the multipart encoder verifies the hash while reading the exact bytes that
will be sent.

## Settings and Secret Storage

`settings.json` is read and saved whole through `AgentSettingsManifestStore`:
callers see the API keys and sign-ins in the manifest, wherever they are.
`AgentSettingsSecretsStore` joins the file and the store, `AgentSettingsSecrets`
takes the secrets out of the JSON and puts them back, and a `SecretVault`
(`Support/Secrets`) keeps one block of bytes per support directory. The store
belongs to a file named `settings.json`; a manifest saved under another name
keeps its secrets.

**What is secret.** The entries of `remoteAPIKeysByProviderID`,
`chatGPTSubscriptionCredentials` and `anthropicSubscriptionCredentials` with
tokens, `subscriptionAccounts` (kept whole when a further account holds tokens),
`telegram` (kept whole when it has a `botToken`), and the password in the
`baseURL` of a provider. The file loses those keys and values, and a further
account keeps its place with empty tokens, so that an earlier `zen` can still
open the file.

| | macOS | Linux and WSL (Glibc) |
| --- | --- | --- |
| Vault | `KeychainSecretVault` | `SystemdSecretVault` |
| Data | A generic password of `login.keychain-db`, opened by path: service `com.zencode.settings-secrets`, account the real path of the support directory, label `ZenCODE` | `<support>/settings.json.secrets`, encrypted by `/usr/bin/systemd-creds --user` with the credential name `zencode-settings-secrets` |
| Needs | The login keychain | `/run/systemd/system` and systemd 256 or later |

The keychain is named explicitly because a process that cron started does not
have the login keychain in its search list. A platform without a vault, and
every test process, gets `UnsupportedSecretVault`. A test process is recognized
by the test library it has loaded, or by the program the kernel reports, never by
its arguments or environment. A vault that is not ready is asked again for up to
10 seconds. A `systemd-creds` that did not get all of its input, although it did
not stop reading it, is not ready: its answer is never taken for a loss.

On Linux, while there is no `settings.json.secrets`, a test encryption and
decryption decides whether systemd is a store. The vault is `unsupported` only
for a known reason: systemd is not running, `systemd-creds` is missing or older
than 256, the credential socket is missing, or the user has no permission. Any
other failure of the test is not ready, and is not remembered. In the first 3
minutes after the computer starts, a missing socket and a refused permission are
not ready too. A missing socket, a refused permission, a success, and the
version of `systemd-creds` stay in memory. Once the file exists, the vault is
never `unsupported`.

The secrets stay in `settings.json` in two cases only:

- the vault answers `SecretVaultError.unsupported`;
- the store does not take them, although it answered that it holds none, the
  file names no generation, and the file still has them
  (`Start.wasNeverMoved`). Saves, setup, and token renewal then go on in the
  file, with one warning per process, and each of them tries to move the secrets
  again.

Otherwise a vault that is unavailable, refuses the program, or fails stops the
operation. Secrets that were moved to the store never go back to the file.

**Persisted schema.** `settings.json` stays at version 15 and gets the optional
key `secretsGeneration`, which is not a secret:

- `<configuration id>.<generation id>` names the generation of the store that is
  in force;
- `file` means that the secrets of the file are the only ones, whatever the
  store holds (a backup import writes it);
- no key means that the file was written without a store, while the store did
  not take its secrets, or by something that does not know the store.

The stored block holds the generations, the oldest first:

```json
{"version":1,"generations":[{"id":"<configuration>.<generation>","secrets":{}}]}
```

`secrets` keeps the keys and the shape of `settings.json`, plus
`providerBaseURLs`, the base URLs that hold a password, by provider. A block of
another version is refused.

**Order of the writes.**

1. The new generation joins the one in force in the store, and is read back.
2. The `settings.json` that names it replaces the previous file. This rename is
   the commit point.
3. The previous generation leaves the store.

Whoever stops in between, or puts the previous file back, is on the previous
generation again. So the journal of a setup restores the secrets by restoring the
file, and does not contain them; it does only while the secrets stay in the file.
A change of secrets alone, such as the renewal of a token, replaces the
generation in force with one write.

**Reading.** The secrets of a file that names no generation are the newer ones,
for example after an earlier `zen`, a backup, or the user wrote it: they win,
the store gives what the file lacks, and they move to the store before anything
else is written, unless the store does not take them. A file that names a
generation that is gone gets the ones of the same configuration. For such a file,
a store that holds nothing, or holds another configuration, is an error: two
configurations are never mixed. Results are cached per `settings.json` until the
file or the store changes.

**Startup.** `AgentSettingsManifestStore.prepareSecrets(operatorIsPresent:warningSink:)`
is the first thing a process does with the settings, before
`AgentProviderKeyMigration`. It moves the secrets that are still in the file.
Only with an operator may the system open a window, for example to ask for the
keychain password after an update of a `zen` signed ad hoc. A store that does
not take the secrets of the file is a warning, once per process: the file keeps
them, and the next start or save tries again.
Secrets that cannot be read throw. `zen` calls it for every mode, `--setup`, and
`--ui`, with an operator only in an interactive terminal for the TUI, setup, and
`--ui`; ACP goes on after an error and reports it as `auth_required`. The macOS
app calls it in `ZenAppRuntime.readLaunchConfiguration`, with an operator.
`--help`, `--version`, `--doctor`, and `--install-features` do not call it.

**Errors.** `AgentSettingsSecretsError` is public. It is never the error of a
missing or invalid `settings.json`.

| Case | Meaning |
| --- | --- |
| `unavailable` | The store does not give the secrets now, or to this program, or fails without saying that they are lost. |
| `unreadable` | Nobody can read them any more: they are gone, damaged, or of another computer or configuration. |
| `undecryptable` | Linux: the key of the system is missing, or the security chip refuses, as after a change of Secure Boot. Putting that back makes them readable again. |
| `notSaved` | The store did not take them. |

`systemd-creds` prints the same message for every error of the system. So after a
failed decryption `SystemdSecretVault` makes the same request with
`/usr/bin/varlinkctl`, which tells the errno: `ENOENT` and `EPERM` mean
`undecryptable`. With another errno, without `varlinkctl`, or in the first 3
minutes after the computer starts, the error stays `unavailable`.

Only for `unreadable` and `undecryptable` does `zen --setup` offer to start over
without the secrets (default No), also when there is no `settings.json`; for
`undecryptable` it first says how to recover them. **Reset configuration**
deletes such secrets too. When a later step fails, the files come back but those
secrets do not, and the error says so. When the store cannot be read for another
reason, such as a locked keychain, the reset changes nothing.

**Token renewal.** `SubscriptionCredentialRenewal` asks the server only when the
settings can be read and the new token saved: the store has just taken a write,
or the secrets are still in the file. New credentials that still cannot be saved
stay in memory, with a visible error, and are saved before anything else is
requested for that account.

**Backups.** The archive holds a complete `settings.json`, built in a
`.zencode-import-settings-<UUID>` directory inside the support directory, and
never `settings.json.secrets`. An export that cannot read the secrets fails. An
import marks the new file with `secretsGeneration: "file"` when the store of this
computer holds secrets or cannot be asked.

**Manifest coordination.**
`SensitiveManifestCoordination` is the cross-process ownership boundary for
cooperative writes and destructive reset of application-support manifests.
Setup captures a read-only compare-and-swap baseline, validates the final
`settings.json`/`agents.json` pair, and commits it under one lock with a
restrictive recovery journal. For the settings the baseline compares what they
hold, their secrets included, rather than the bytes of `settings.json`, so that
moving the secrets to the store meanwhile is no concurrent change; it compares
the bytes when it could not load them. Transactional publish/delete steps
synchronize the parent directory so journal, manifests, and cleanup retain their
ordering across system crashes. The journal is rollback-first: successful unlink
is the commit point, while any earlier interruption restores the original
generation.
Delegation loads the pair under that same lock and completes such recovery
before routing. Individual
files continue to use `SensitiveFilePermissions` for symlink rejection, `0600`
temporary inodes, data synchronization, and atomic rename. Test and embedding scopes
that need a different support root use `AppStorageDirectory`'s lexical
`TaskLocal` override; the historical process-wide override remains compatible.

### Secrets in tool results

`ToolOutputSecretFilter` (`Tools/SecretFilter`) holds, for the whole process, the
secrets of the settings and the keys and tokens of the environment variables in
`ToolOutputSecretFilter.environmentKeys`. `DirectToolExecutor` applies it to
every result it builds (output, error text, and verification), before
truncation. `DirectExecJobTranscript` applies it to each poll and to the output
of the ACP terminals. While a job runs, a possible beginning of a secret at the
end of the output, of 8 bytes or more, waits for the next read. When the start
of a transcript was dropped, the first bytes that are left are not shown either:
they could be the end of a secret. `ToolOutputSecretMatcher` replaces the exact
values of at least 12 bytes, and their JSON, percent, and Base64 forms, with
`[redacted by ZenCODE]`. A new kind of secret in the manifest must be added to
`AgentSettingsManifest.toolOutputSecrets`, and a new environment variable that
holds one to `environmentKeys`. The limits are in
[security.md](security.md#secrets-in-tool-results).

## macOS Code Signing

`zen` and `ZenCODE.app` are signed with a local, self-signed identity, so that the
Keychain and the privacy permissions (TCC) recognize each version as the same
program. `ZenCodeSigning` (`Support/App`) declares the identifiers, the
entitlements, and the usage descriptions.

- `Scripts/signing-support.sh` creates the certificate
  `ZenCODE Local Code Signing` in the login keychain or in
  `ZENCODE_SIGNING_KEYCHAIN`, and chooses it by its SHA-1, since any program can
  create one with the same name. The private key cannot be exported and no
  program is trusted to use it, so macOS asks to confirm every signature. Never
  import it with `-T <program>`, and never call
  `security set-key-partition-list` on it.
- `Scripts/install.sh` first checks the directory of the `zen` it installs, and
  every directory above it, both as the path names them and as links such as
  `/var` and `/tmp` resolve them. When the user owns or can write one of them,
  `zen` is signed ad hoc: no certificate is used or created.
- Otherwise an existing certificate is used again only when it signed the
  installed `zen` and the user neither owns nor can write that file. Else a new
  one is created. The other certificates with that name are listed, never
  deleted.
- `Scripts/install.sh` links an `Info.plist` into `zen`
  (`Scripts/GenerateZenSigningFiles.swift` writes it) and signs it with the
  identifier `zen`, the hardened runtime, and the entitlements. The designated
  requirement names the identifier and the certificate. In CI, as root, over SSH,
  outside a graphical session, or without an answer within 180 seconds, `zen` is
  signed ad hoc.
- `zen --ui` signs the app with the certificate of the running `zen`, read from
  the signature the kernel holds for the process, never from a file.
- The entitlements allow the microphone, calendars, contacts, and Apple events.
  Library validation stays on. Never add
  `com.apple.security.cs.allow-dyld-environment-variables` or
  `com.apple.security.get-task-allow`.
- Do not change the identifier `zen`: it is part of the requirement and names the
  `UserDefaults` domain of the trusted folders.

## Scheduled Runs in the Login Session

cron runs its jobs outside the login session of the user. There the login
keychain is locked, and macOS cannot ask for a privacy permission. So on macOS a
`zen` that cron started has launchd start it again in the session, and waits.

- **When.** `ZenCronSession.isNeeded`: a run with `/usr/sbin/cron` among its
  ancestors that nobody types in, that is a headless run, `--telegram`, `--acp`,
  or the chat without a terminal, which reads a pipe or a file. `ZenCODEMain`
  checks it before it reads the secrets or the settings. A run from a terminal,
  SSH, launchd, `/cron run`, or a script that cron did not start runs where it
  is, and so does the chat in a terminal. `--setup` and `--ui` never move.
- **How.** The `zen` of cron (`ZenCronSession.run`) creates a job directory in
  `<support directory>/cron`, not in a temporary directory, which a sandboxed
  command can write. There it opens a Unix socket, and starts a launchd job
  in `gui/<uid>` with `launchctl bootstrap`. That job is
  `zen --cron-session <socket>` (`ZenCronSessionHost`, internal and not listed by
  `--help`), which reads no settings and starts only its own executable. The
  arguments, the environment, the working directory, and the standard streams go
  through the socket, so none of them is in the launchd job or in a file.
- **End.** The first `zen` ends with the same exit status or signal as the run,
  and forwards `SIGTERM`, `SIGINT`, `SIGHUP`, and `SIGQUIT`. The job is removed
  when the run ends. If the `zen` of cron is killed, the host stops the run and
  removes the job. If both are killed, launchd ends the processes of the job, and
  the next run that cron starts removes what is left.
- **No session.** Without a login session the run fails with
  `ZenCronSessionError.noSession`.
- **Permissions.** macOS holds the host responsible for them, and records them
  for the path of the `zen` that cron ran.
- **Crontab.** `/cron add` writes `zen`, which cron finds on the `PATH` of the
  block. `RetiredZenCRON` converts the lines that run ZenCRON when `/cron` or
  `zen --setup` reads the crontab. It changes only the executable, and leaves the
  block where it is. **Clean support directory** deletes `<support>/bin/ZenCRON`
  and `<support>/zencron` once no crontab line names ZenCRON.

On Linux cron runs `zen` directly.

## Command Sandbox

The commands of `local.exec` that nobody approved, in the foreground or in the
background, run in `FeatureProcessSandbox` (`Sources/FeatureKit/Process`). What
a user sees, the writable paths, and the limits are in the
[ZenCODE guide](zen.md#command-sandbox). Feature processes, local MCP servers,
and `zen` itself are not sandboxed.

**Who runs in it.** `DirectToolExecutor` decides for each call, before it starts
anything:

- there is no sandbox when `commandSandboxEnabled` is `false` or
  `FeatureProcessSandbox.unavailabilityReason()` gives a reason
  (`DirectExecSandboxes.usableSandbox` logs each one once). The call then sends
  the ordinary request, and an approved command runs unconfined;
- a call with `unsandboxed` sends the same request, with ` outside the sandbox`
  after its title. The title has no part in what an "always" covers;
- any other call sends it with `AgentToolAuthorizationContext.preapprovalCheck`
  set (`AgentToolPreapprovalCheck`). `ChatToolConsentAuthorizer` answers it from
  the earlier decisions, without asking a host, and a command that is not
  approved runs in the sandbox. A handler that does not answer decides as for
  any request: an approval runs the command unconfined, a refusal runs nothing.
  Full access admits the request before any handler, so nothing answers and the
  command runs unconfined.

**Core.** `FeatureProcessSandbox` (`package`) turns a command into one that
starts the running program again as its helper, which enters the sandbox of the
system and becomes the command. Its properties:

- The type has no way to run a command without the sandbox, or with the
  network. Where there is no sandbox, `launch(executableURL:arguments:)` throws,
  or the started process ends with status 71 (`failureExitStatus`) without
  running the command.
- It restricts writes and the network. Reading stays free. The network that is
  left is the Unix sockets with a path and, on Linux, a loopback that the
  processes of one command share with nobody else.
- Paths are resolved to real paths once, when the value is created
  (`FeatureSandboxPath`), and the temporary directories and caches, which every
  value shares, once for the process, when its first value is created
  (`FeatureSandboxSharedPaths.all`). A value created later would follow a link
  that a command put in the place of a directory, so none can be put there: on
  macOS the profile protects every writable path and the names on the way to it
  (`writablePathEntries`). Landlock cannot, so on Linux a shared path with a name
  inside another writable path is left out (`FeatureSandboxPolicy`).
- No command gets a temporary directory of its own: what one leaves there, the
  next ones find.
- A command cannot type in the controlling terminal of the program that starts
  it (`TIOCSTI`).
- The support directory is never writable, except a workspace inside it.
- A `.git` file of a workspace never widens it by itself: the Git directory it
  names must already name this worktree back, by a path without links
  (`FeatureSandboxGitDirectory`).
- The helper becomes the command with `execv`, so its process identifier and
  group are those of the started process.

**Systems.** On macOS `FeatureSeatbelt` builds the profile, which the helper
applies to itself with `sandbox_init_with_parameters`. No header declares that
function, so it is looked up with `dlsym`, and without it, or in a process that
already is in a sandbox (`sandbox_check`), there is no sandbox. Paths reach the
profile only as parameters. It denies the network but the Unix sockets, and the
services that resolve names and download for others (`mDNSResponder`,
`com.apple.nsurlsessiond`). It also denies writing preferences, attaching a
debugger outside the sandbox, opening applications, sending Apple events,
mounting a volume outside the writable paths and `/Volumes`, and every `ioctl` on
`/dev/tty` and on the device of the controlling terminal, which it reads from the
kernel at each launch. On Linux the helper enters a user and a network
namespace with a loopback of its own (`FeatureNetworkNamespace`), gives up the
controlling
terminal, and `CAP_SYS_ADMIN` if it has it, restricts writes with
`FeatureLandlock` (Landlock version 3 or later), and filters `io_uring` and the
socket families with `FeatureSeccomp`. The order matters: Landlock would refuse
what the namespace writes. Whether a Linux system allows all this is known by
starting the helper once without a command.

**Helper.** `Process` has no step between its fork and its exec, so what it
starts is the running program, as `--sandboxed-command <policy> <executable>
[<argument>…]` (`FeatureProcessSandboxHelper`, not listed by `--help`). A
program that wants the sandbox calls the public
`CommandSandboxHelper.runIfRequested()` (`ZenCODERuntime`) first in its `main`,
which serves that command line, or else registers the program as the helper;
`ZenCODEMain` and the entry point of the macOS app do (see
[Embedding](embedding.md#command-sandbox)). A helper that cannot confine itself,
or cannot start the command, ends with status 71 without running it. On macOS
the system refuses a sandbox inside another with other rules, and accepts one
with the same profile.

**Executable of the helper.** On Linux it is `/proc/<pid>/exe`, which stays the
running version after an update replaced the file. On macOS it is the path the
program was started with (`_NSGetExecutablePath`), links included, because an
update can change where they lead and remove the file of the running version.
When there is no executable at that path, the sandbox is unavailable, with a
reason that asks to restart ZenCODE. The helper starts outside the sandbox, so on
macOS:

- the profile denies writing the executable and the libraries it loaded that are
  not of the system (`runningFiles()`), and replacing any name on the way to
  them. These rules come after every rule that allows, because the files can lie
  in a writable path, such as the build directory of the workspace: there a
  command cannot build the running program again;
- the helper is started without `DYLD_` variables
  (`FeatureProcessSandbox.launchEnvironment(_:)`), which would make it load the
  libraries that they name.

**Limits of that protection.** On macOS it binds only the sandboxed commands of
the same process: the file tools, such as `local.move`, the commands that run
unconfined, and the commands of another `zen` that works on the same workspace
and runs from other files can still replace these files. It covers neither a
link that leads to a library, because the loader reports only where it leads,
nor a hard link to the executable made earlier. On Linux the `LD_` variables of
the environment still reach the helper.

**Lifetime in a session.** `DirectExecSandboxes`, a property of
`DirectToolExecutor`, keeps one value for each session id and workspace: the
working directory and the `SessionWorkspaceRoots` of that session, never the
`workingDirectory` of the call. It creates the value at the first `local.exec`
with the sandbox on, before any consent request, and keeps it until
`removeToolProviders(sessionID:)` or `shutdown()` of the executor. The public
`DirectExecJobRuntime.startBackgroundJob` runs its job without a sandbox:
authorizing it is up to the caller.

## Provider Boundary

ZenCODE composes its agent backend from remote providers reached over the
network: OpenAI-compatible HTTP endpoints, the browser-authenticated
subscription bridges, and the live WebSocket models (see *Live voice* under the
Compatibility Contract). This remote-provider boundary is an intentional,
announced compatibility migration, not an incidental gap: the runtime holds no
model weights and performs no inference in-process, so generation, token
budgeting, and any model/attention cache belong to the provider. The backend is
chosen in one place of the runtime,
`ChatSessionRuntimeFactory.productionBackendFactory`; `zen` and a host app are
composition roots that inject it; no other layer of `ZenCODERuntime` or
`ZenCODECore` chooses a backend.
The chosen remote provider reaches the runtime through the same runtime
contracts described below. The
client-side persistence surface stays local and provider-agnostic: session
snapshots, checkpoint trees, task graphs, permissions, feature manifests, and
the session cache-key formats survive a change of provider, while only transient
per-request model state is rebuilt.

The prompt-skill tools (`skills.list`, `skills.read`) are intrinsic, always-on
tools owned by `AgentCoreSessionRunner` as a per-session mutable
`PromptSkillSessionProvider`. Their descriptors and the single static skill
instruction in the system prompt are part of the stable remote session identity
from creation — even with no skills selected — so adding or removing a skill
updates only the provider snapshot (via `updatePromptSkillSelection`) and never
the system prompt, allowlist, cache key, history, or remote continuation. The
model discovers the current selection at runtime through `skills.list` and loads
guidance through `skills.read`. `skills.list` remains metadata-only; it never
includes prompt bodies, source directories, or resource contents. `skills.read`
returns the normalized absolute installed `sourceDirectoryPath` when available
so relative resources and script paths can be resolved against the real skill
directory. That installed path takes precedence over stale/example paths in
skill guidance. `skills.read` is a reader, not an executor: it cannot access
arbitrary filesystem paths and accepts only selected-skill guidance or relative
regular resources within that skill's boundary. For referenced scripts,
guidance to use `local.exec` is conditional on the tool being available and the
specific command being authorized by the local-execution permission policy. If
`local.exec` is unavailable or unauthorized, the model must report a blocker
rather than inspect the script or infer/invent a path. When no source directory
is available, the read output says so and likewise requires a blocker instead
of an invented path. Resource paths remain relative, are resolved under the
selected skill's boundary, and are rejected when they traverse that boundary
or are not regular files. Revocation is non-retroactive
(it blocks future reads but cannot erase guidance already in the conversation
without sacrificing the continuation). A session persisted with a legacy
eager/lazy skill catalog is normalized to the static instruction on restore,
which is a one-time full replay; subsequent selection changes are cache-stable.

A delegated agent has a provider of its own. `DirectSubAgentRuntime` opens its
session with a `PromptSkillSessionProvider` that holds the installed skills its
profile declares (`AgentProfile.selectedSkillNames(availableSkills:)`), read
from the catalog when the agent is created. Nothing reaches it from the session
that delegates: that session's selection is neither inherited nor merged, and a
profile without skills yields an empty `skills.list`.

A prompt skill has exactly one identifier: its canonical name, the `name:` of its
`SKILL.md` front matter. `PromptSkill` has no `id`; `sourceHash` is a fingerprint
of the content, kept as metadata, and is neither an identifier nor a comparison
key (it changes with every edit of the skill). `PromptSkillCatalog.discover` reads
each search root in order. A folder that holds a `SKILL.md` is a skill and is not
searched further, so a `SKILL.md` below it is one of its resources, not another
skill; folders without one are searched, so skills can be grouped. Skills are
deduplicated by name, compared with the key described below: the first search
root wins,
then the folder `/skills install` writes to (`<root>/<name>`), then the shallower
folder, then the path order, so the choice never depends on the order in which the
filesystem lists the entries. A symbolic link to a folder that holds a `SKILL.md`
is a skill, read through the link, and a search root may itself be a link to a
folder. A linked folder without a `SKILL.md` is never searched, so a link can
neither loop nor bring in skills that could not be uninstalled one by one:
`PromptSkillInstaller.uninstall` removes a linked skill with `unlink`, never the
folder it points to, and `/skills install` never copies a link, so only the
operator puts one in the catalog. Whatever is left out (a `SKILL.md` that cannot
be read, a duplicate, a broken link, a linked folder that is not a skill) is
returned as `PromptSkillCatalogIssue` values, and `/skills` lists them. Every
comparison of a skill name uses one key (`PromptSkillCatalog.skillNameKey`): case
and accents are ignored and any run of characters that are not letters or digits
counts as one separator, so `pdf_tools`, `PDF Tools`, and `pdf-tools` name the
same skill in a profile, in `/skills` and `--skills`, in a saved session, and in
`skills.read`. The name is what every layer exchanges:
`skills.list` returns only each skill's `name` and `description`, and
`skills.read` takes that name (exact first, then with that key; a title or a
hash selects nothing, and an ambiguous match lists the candidate names); the
session selection (`ChatSessionSelection.skillNames`) and the menus hold names;
and saved sessions persist the selection as `selectedSkillNames`. A session saved
while skills were identified by hash carries `selectedSkillIDs` instead: it still
loads (the old key is ignored, the format version is unchanged) with no skill
selected. In `agents.json` a profile declares its skills as
`"skills": [{"name": "…"}]`, matched to the installed skills by name with that
key, never by `title` or `summary` (optional metadata). An entry
without a usable `name`, such as the former `{"id": "<hash>"}`, makes the
manifest invalid (`AgentProfileSkillDecodingError`, through
`AgentProfileStoreError.invalidFile`); there is no migration: the launch and
`zen --setup` name the profile, and setup offers to rewrite the file, keeping a
copy as `agents.json.invalid`, after which the skills are selected again.

Remote generation has one cross-platform transport stack. HTTP/1.1, incremental
SSE, and ChatGPT Responses WebSockets under `Remote/Generation`, the ChatGPT
client/task/pool, Anthropic messages, and the live models' WebSockets under
`Remote/Realtime` are expressed as `RemoteHTTP*` /
`RemoteWebSocket*` values and executed only by `RemoteTransportCore` on
SwiftNIO. Those paths must not select an implementation through platform
conditions, Foundation networking, Network, or libcurl. The `CLibCURLWebSocket`
target and its adapter are retired; no system curl linker dependency remains.

Feature invocations may add an optional `attachments` array to the successful
`--invoke` envelope. Each `FeatureInvocationAttachment` names an absolute local
image path plus its kind and content metadata; `FeatureRunner` emits the field
only for outputs conforming to `FeatureInvocationAttachmentProviding`, so the
legacy envelope remains byte-for-byte unchanged for ordinary feature tools.
`ZenCODECore` must read and validate each declared file before it becomes an
`AgentRuntimeAttachment`, retain it on the tool message in session snapshots,
and map it to the provider's native multimodal form. Chat Completions receives a
text tool result followed by a grouped user image message, Responses receives a
`function_call_output` followed by `input_image` content, and Anthropic embeds
the image content inside `tool_result`. A feature-generated image path must
never be sent to the remote provider as a substitute for the image bytes.

MCP-backed features whose tools change files in another process may also add an
optional `fileChanges` array to the successful `--invoke` and `--serve`
invocation envelopes. Each `FeatureInvocationFileChange` carries an absolute
path, optional before/after text, and an optional explanation when no diff is
available. `RemoteMCPFeatureRunner` emits the field only when it is non-empty,
so the legacy envelope stays byte-for-byte unchanged. The evidence is
transient and advisory. `ZenCODECore` drops undecodable lists, relative paths,
and entries beyond the cap instead of failing the tool. It records the rest
through `ExternalFileChangeEvidence` under the same byte, binary, and
compact-diff policy as local writes; the evidence is never persisted.
`xcode-tools` produces this evidence by reading the local filesystem around
`XcodeUpdate`, `XcodeWrite`, `XcodeRM`, and `XcodeMV` calls. It never makes
extra Xcode content reads.

Feature manifests may opt into the additive `supportsPersistentSession` flag.
For those features, the session-owned `SwiftFeatureRuntime` starts one private
`--serve` JSON-lines process and reuses it for runtime discovery plus subsequent
invocations; reload, explicit shutdown, or runtime teardown closes the process.
The transport is opt-in and internal: the one-shot `--list-tools` and
`--invoke` commands and their JSON envelopes remain stable, next to
`--preflight` and the `preflight` operation of the persistent channel, which are
sent only for a tool that declares `requiresPreflight`. The process answers one
request at a time. The timeout of a request starts when it is sent, but behind a
request without one, such as the tool list of a session, it also bounds the wait.
When the caller of a request is cancelled, the host sends a `cancel` frame with
the id of that request and waits up to two seconds for its answer, which it
discards: a process that answers stays alive, with the connections it holds, and
one that does not is closed. The service reads its input while a request runs: a
`cancel` frame cancels that request, or answers a queued one with an error
without running it, and the end of the input cancels what runs and ends the
process, after at most two seconds for a request that ignores the cancellation. A
feature that predates `cancel` skips the frame.
`xcode-tools`
uses this mode so its package-local MCP executor and Xcode consent live for the
whole ZenCODE session instead of being recreated for every tool call.

For the unified `macos-tools` feature (package and executable: `macos-tools-feature`),
`macos.run` declares a preflight, which says which calls need consent. After the
gate step returns, the host sets `hostGatedToolName` on the persistent
invocation, outside `inputData`, and the feature refuses `macos.run` without it,
so a host that cannot gate it does not run it. One-shot invocations and old
hosts do not supply it. The optional field is omitted on other requests.
A grant of the former `desktop-tools` package does not enable the unified
package or its desktop controls; `macOS`, its earlier ID, still names it.

**Screen share of `macos.screen`.** The host knows a source of live frames only by its contract (`hostContract.liveFrames`), never by name. The unified feature's `screen.frame` and `screen.ended` events travel on the persistent `--serve` channel as additive event lines, `{"id","event","attributes","data"?}` with `data` base64. `FeaturePersistentService.emit(_:)` writes one whenever the service is running: it is the feature that checks, once, when a capture starts, that the host declared `FeaturePersistentRequest.hostAcceptsEvents`, which it reads as `FeatureContext.hostAcceptsEvents`. The field is omitted when it is nil, so an older request is unchanged, and an older host skips the lines. `FeaturePersistentProcess` reports them to its `eventHandler` as `FeaturePersistentProcessEvent` (`.event`, `.processEnded`). Responses and events share one writer under a lock, one line per write. `zen` installs the handler on every persistent feature process, `SwiftFeatureScreenShare` takes the events only of the feature that serves the open share, and `hostAcceptsEvents` is declared only on a call that involves live frames: of a source, or with `liveFrames` in its preflight. The share (`SwiftFeatureScreenShare`) is one per `zen` process and belongs to the executor and session that started it (`DirectToolExecutor+ScreenShare.swift`). It opens just before the feature is invoked, so a first frame that arrives before the answer is kept. Each new capture gets a host UUID, carried separately from the tool arguments as the optional `FeaturePersistentRequest.eventStreamID` / `FeatureContext.eventStreamID` and echoed in `attributes.captureID` on both events. A repeated `start` keeps that ID. A different capture cannot take over a running stream: its start must wait for the previous stop or be retried. The feature scopes status and stop to that ID, and the host checks it when applying events and replies, so delayed frames, ends and cleanup cannot affect another capture, even for the same owner. The five-minute deadline lives only in the feature, which counts it from the first `start` (a repeated start does not extend it), stops the capture, and emits `screen.ended` with `reason` `expired`; `zen` keeps no deadline of its own. The share closes on `screen.ended`, on `stop`, when that session closes or the executor shuts down (a change of model or agent replaces the backend), both of which stop the capture, and on reload, feature-process exit, or runtime teardown. The `reason` values are `stopped`, `expired`, `display_unavailable`, and `capture_failed`. A `start` goes through the same admission as any other tool of the session, with no consent of its own. The host refuses it before the feature is invoked, and only for a session that has the tool, when the selected model cannot take frames (with the feature's `unsupportedModelHint`), when the call has no session, when another session has a live share (the session that shares restarts its own), when the session already shares through another tool, or when the catalog lists the tool in `liveFrameTools` but the installed feature declares no contract for it, and then asks to update the feature, or to try again when its tools could not be read; a `zen` that does not accept events is refused by the feature itself (`ScreenController.swift`), which fails the start when `FeatureContext.hostAcceptsEvents` is not set. A `start` that fails, throws, or does not answer `"streaming": true` closes the share; one that does answer it but finds the share closed meanwhile (a child that died while starting, or the end of that capture) stops the capture and fails with an error, so nothing is reported as shared. A repeated `start` of the session that shares changes nothing: the feature keeps its deadline, and the host keeps the latest frame and its sequence. A `stop` from another session than the one that shares is refused without reaching the feature, which has a single capture; the `stop` of the owner, and a `status` that says it is not streaming, close it. A `status` from a session other than the one that shares gets the host's own answer, `streaming: false` with the reason in its `summary`, and never reaches the feature: that session receives no frame. The feature captures the main display, video only, as JPEG frames of at most 768 px on the long side at quality 0.6, at most one per second and only when the screen changes; it creates no URL, opens no listener, and writes no file. Turn-based models (Chat Completions and Responses, Anthropic API, Anthropic and ChatGPT subscriptions) get the latest frame only in the outgoing copy of each request, one per prompt and per tool round, never in the history, saved sessions, compaction, or memory; a ChatGPT subscription request then goes without `previous_response_id`, and an Anthropic subscription keeps its cache marker on the last real block. A provider that rejects the image gets one retry without it, after which the session receives only a short text note. Gemini models that are not live, reached through the OpenAI-compatible endpoint, get the frame as an image, since that endpoint documents no video.

**Visual assistance.** A frame received during `start` is buffered, but not delivered until the feature confirms streaming for that capture. `RemoteGenerationClient.screenGuidance(from:)` joins the host's own rules, above all those that protect the user, with the `guidance` the feature declares; it belongs to the sharing session, not to the tool catalog, agent profile or saved history. Turn-based requests carry it in the frame label; OpenAI Realtime carries it in the same removable item as the image. Gemini Live receives it in the outgoing `start` result on an existing connection or in setup when connecting during a share. The capture ID is part of the Gemini connection fingerprint: once the capture ends, the client retires that context between turns and cannot resume it for another capture. No frame initiates a response.

**Pointer coordinates.** `macos.run` defaults to global Quartz points. For `coordinate_space: "screen_normalized"` (also on individual batch steps), its preflight answers `requiresActiveCapture`, and the host passes the capture ID outside the arguments only to the owner of a confirmed share of that feature with a usable frame; otherwise it does not run the call. The feature checks the capture, deadline and unchanged main display at execution of each step. It maps fractions of the entire frame to the captured display's `CGDisplayBounds` in points, not JPEG or backing pixels, then uses the existing pointer validation and event path. A fraction of 1 stays on the last point of the display.

**Frames after a call that may change them.** The feature sends a frame only when the screen changes, at most one per second, so the frame a turn-based request carries right after a `macos.run` action usually predates it. When a call whose preflight answered `mayChangeFrames` ends, successfully or not, `DirectToolExecutor.trackingScreenShare` records a mark on the confirmed share of its owner (`SwiftFeatureScreenShare.markFrameChangingCall(for:by:at:)`): the sequence of the latest frame received (0 before the first one; the feature numbers frames from 1) and the `ContinuousClock` instant. A later action replaces it; a new share, even of the same owner, starts without one; another owner never reads it, and a share awaiting its start takes none. `macos.run` decides it in `DesktopConsentPolicy`: the actions `permissions`, `system_info`, `list_apps`, `list_windows`, `list_elements`, `read_text`, `screenshot`, `zoom`, `read_clipboard`, `write_clipboard`, `wait` and `wait_for` (read trimmed and in lowercase) only read and leave no mark; a `batch` marks when one of its `steps` may; a missing or unknown action marks. `macos.draw` declares `mayChangeFrames` for `draw` and `clear`, not for `status`. The three turn-based request paths (Chat Completions and Responses, Anthropic API, Anthropic and ChatGPT subscriptions) read the frame with `RemoteGenerationClient.settledScreenAttachment`: with a mark and no frame newer than it, the request polls the share (`screenFrameActionPollInterval`, 75 ms, cancellable) until a newer frame arrives or `screenFrameActionSettleLimit` (1.5 s) from the end of the action has passed, without waiting when it already has. There is no wait without a mark, without a share, for the note of a model that refused images, or for a request isolated for the memory. The frame then travels as `RemoteScreenAttachment.frameAfterCall`, whose label adds one sentence after the capture time: that the frame arrived after the last action of that tool ended, or that it was captured before it ended and the screen has not visibly changed since, so the action may still be in progress or have had no visible effect, followed by the feature's `staleFrameHint` (for `macos-tools`, to verify the real state with `macos.run` before repeating or forcing it). Without a mark the attachment and its label are unchanged. Like the frame, the sentence lives only in the outgoing request. Live models are unaffected.

**Session exposure of Builder features.** The rule that arguments written by
the model never change the tools of a session has one explicit, narrow
exception. A generated feature (a feature ID that is not a catalog ID) that a
delegated Builder sub-agent built successfully (`feature.build`, or a
`feature.scaffold` or `feature.install` that built it) under the generated
features root, and that is loaded now (enabled, with the executable that build
produced), is exposed to the session that delegated that sub-agent. A bundled or
optional feature, and the local copy of one that keeps its ID, is never exposed
this way and stays under `/tools`; a generated feature that already existed is
exposed only if the delegated Builder rebuilds it in that delegation. Its tools
are listed from the model's next round in the same turn, without `/tools`, and
the first `agent.*` result of the session that follows announces them once.

- *State owner.* `SwiftFeatureRuntime`, the actor the coordinator's
  `DirectToolExecutor` shares with the sub-agents it creates (it injects its
  runtime into every sub-agent backend context), keeps two in-memory maps
  keyed by session ID: for each feature built, the standardized path of the
  executable that build produced, and the IDs already announced. Whether a built
  feature is exposed is evaluated on every read, per loaded bundle
  (`isExposed(_:sessionID:)`): the bundle must have the registered ID, be a
  generated one, and run the executable that build produced. A disabled feature
  is therefore not exposed, another loaded bundle with the same ID that runs a
  different executable is not, and a deleted feature is forgotten by every
  session.
- *Key.* The ID of the session that called `agent.create` (the raw executing
  session, not the root room): `BackendContext.delegatingSessionID`, carried
  by `AgentRuntimeConfiguration` into the child's `ToolExecutionContext`.
- *Registration.* Only a `DirectToolExecutor` whose context is a sub-agent with
  the profile role `builder` passes its `delegatingSessionID` to
  `SwiftFeatureRuntime.executeManagementTool(toolCall:delegatingSessionID:)`.
  The identity is the one the runtime set when it created the sub-agent. With
  it, `recordBuilderOutcome` registers a successful build only if the feature ID
  is not a catalog ID (`bundledFeatureDefinition(id:)`), the built manifest is
  under the generated features root (`featureRootURL()`), and the calling task
  is not cancelled; it keeps the path of the executable the build produced. The
  decision therefore depends on the caller identity the runtime set, the real
  outcome of the build, and the checks on ID, path, and executable. The
  arguments the model passes name the feature to build but cannot change that
  identity, the delegating session, or those checks, and the contents of the
  package are what the Builder wrote. Every other caller registers nothing, the
  terminal's `/feature` and a Builder session started by the operator
  included.
- *Namespace guard.* For the same delegated caller, `feature.scaffold`,
  `feature.build`, `feature.install`, and `feature.enable` call
  `ensureDelegatedFeatureNamespace` before anything is written, copied, built,
  or enabled (`feature.enable` checks the manifest on disk, and only when there
  is one). The entries it checks are the tool names, the aliases, the declared
  tool name prefixes, and the prefix derived from each tool name (up to its last
  dot); no prefix is derived from an alias, which is checked as a tool name. It
  refuses a feature when an entry is not exposable (`isExposableToolName`),
  starts with the namespace of a core catalog tool (`coreToolNamespaces`: each
  core name up to and including its first dot, such as `local.` and `skills.`,
  so `local.read.pdf` and `skills.list.x` are refused), or, as a prefix,
  covers a core name; or when it collides with another loaded feature (one with
  a different ID): it equals one of its tools or aliases, falls under one of its
  prefixes, or, as a prefix, covers or extends a tool, an alias, or a prefix of
  it. Any other caller keeps the general validation alone. After every reload
  of the bundles, whoever causes it, `reloadFeatureBundles()` runs
  `revokeExposuresOutsideTheirNamespace()`: in each session, the exposure of a
  registered feature whose exposed bundle no longer passes the same check is
  revoked. A feature without such a bundle (not loaded, or loaded with another
  executable) stays registered and is checked once it has one, and a revoked
  feature is exposed again only by a new delegated build that passes the check.
  The guard is a check on the ordinary path, not a sandbox: the Builder has the
  file tools and can rewrite the files of the package, `feature.json` included,
  after the build, and nothing prevents a restart or the reload of another
  session from loading the rewritten manifest, whose feature can then claim
  another namespace for the sessions that select it or whose tool list makes it
  relevant, exactly as a Builder run by the operator can. What the guard
  guarantees is narrower: a feature whose loaded routing takes a namespace it
  does not own does not stay exposed automatically.
- *Reads.* `descriptors`, `knownDescriptors`, and `featureToolIsAllowed` take the
  session ID and add the exposed features to the ones the allowlist makes
  relevant. An exposure publishes or grants a name only if `isExposableToolName`
  accepts it: never a kernel feature-management command, the reserved
  `feature.` namespace, or an entry that the allowlist matching would resolve
  to a core catalog tool; and only a name the exposed feature owns, so it never
  grants another tool that shares a namespace. The announcement
  (`featureExposureAnnouncement`) names only those tools, and only names that
  match `A-Z a-z 0-9 . _ -` (1 to 64 characters), at most 20 entries per
  feature followed by `and N more`; a feature whose ID does not match is not
  named. A child delegated with the coordinator's
  own profile under a restricted grant carries `inheritsFeatureExposures`, and
  its executor reads the exposures of the delegating session
  (`featureExposureSessionID(for:)`) by feature ID instead of receiving names
  in its allowlist, so a revocation reaches it at its next call, even if it is
  already running; a child with another profile does not read them.
- *Lifecycle.* `AgentCoreSessionRunner` revokes the exposures of a session when
  it is reset or closed, of every session that runner knows on a reset of all
  of them and on shutdown (the sessions of another runner that shares the
  feature runtime keep theirs), and when a session is created or updated with
  an agent identity (agent ID, name, and role) other than the one it had, or is
  created again after its reset or close. A model change, a compaction, and an
  update of the session options keep them. The `/tools` selection records the
  choice and then revokes the session's exposures: the menu and the summary of
  the active tools show an exposed feature ticked, so a feature left ticked stays
  selected (and goes through the workspace access request that a generated
  feature selected there requires) and one that is unticked is no longer
  exposed. The automatic exposure skips both that selection and that request.
- *Persistence.* None. The maps are never written to a saved session, a
  session snapshot, a checkpoint tree, a task checkpoint, or a feature
  manifest. Only the exposure is transient: the feature stays built and enabled
  on disk, a session with no allowlist sees it like any other enabled feature,
  and after a restart it is selected from `/tools` like any other.

The public additions are source-compatible: `sessionID` and
`delegatingSessionID` default to `nil`, and without them the reads and
`executeManagementTool(toolCall:)` behave as before.

`RemoteTransportCore()` borrows the process-wide NIO event-loop group. Its
HTTP/1.1 connections are kept alive: `RemoteHTTPConnectionPool` holds the idle
ones per scheme, host, port, and TLS configuration (at most 4 per endpoint and
16 in all, for at most 20 seconds each). A connection is parked only when its
response was read to a clean end, neither side sent `Connection: close`, and the
caller neither cancelled nor dropped the body; it is reused only while its
channel is still active, and never by two requests at once. There is no retry
when a reused connection fails, and WebSockets are never pooled. The
transport's `shutdown()` closes the idle connections too. A client
that constructs its own transport closes it during `shutdown()`; an explicitly
injected transport remains owned by its embedding composition root. The ChatGPT
pool follows the same rule: its terminal `shutdown()` closes the transport only
when the pool constructed it. Historical `urlSession`
initializer labels and properties remain typed compatibility values for source
consumers, but are never consulted for generation I/O. The compatibility facade
is deliberately isolated from the transport engine; it preserves API inspection
and injection without restoring a second networking path.

The root ChatGPT Subscription session prefers Responses WebSockets, but transport
availability is session-scoped rather than mandatory. Delegated ChatGPT
sub-agent backends start directly on HTTP/SSE: each delegated backend remains
reusable after completing work, so allowing every one to retain an independent
WebSocket would accumulate uncoordinated long-lived connections across parallel
batches. Structured transient Responses failures and transport failures retry on
a fresh WebSocket within the bounded replay-safe budget, matching Codex; an HTTP
426 upgrade rejection or exhaustion of that budget switches a root logical agent
session to HTTP/SSE for all later turns and tool rounds. The HTTP
scope key combines the logical session with its installation generation, remains
independent of the rotating WebSocket transport ID, and survives continuation
resets without leaking into a recreated session incarnation. Closing that
incarnation fences late activation and cancels any HTTP stream that is opening or
active. The transport client never replays events after replay-unsafe reasoning,
refusal, content, or tool output crosses its callback boundary. At the generation
boundary, an unexpected transient transport interruption receives one bounded
full-turn retry on a fresh transport connection even when provisional stream
callbacks have started: final assistant content and tool calls remain buffered
until a terminal event, so the failed accumulator can be discarded without
duplicating a committed assistant response or executing a tool twice. HTTP/SSE
completion requires a terminal Responses event; `[DONE]` or EOF alone cannot
commit partial output.
Structured `error` events use stable transient identifiers
(`server_error`, `server_is_overloaded`, `slow_down`,
`websocket_connection_limit_reached`, or `previous_response_not_found`) or a
wrapped 5xx status. A `response.failed` event is also retryable by event
provenance after known context, quota, policy, and malformed-request identifiers
have been excluded, matching Codex even when the backend omits a transient code.
When received again over HTTP/SSE, these failures retry within the bounded stream
budget only when no replay-unsafe output crossed the callback boundary. A valid
provider retry delay on a rate-limit failure takes precedence over the local
exponential backoff. Message text or callback errors alone can never activate
that retry. Authentication failures retain their token-refresh path on both
transports.

Each opened HTTP/SSE response and upgraded WebSocket separates its public handle
from the NIO driver actor that the scoped `executeThenClose` run-task retains.
`RemoteHTTPBody` / `RemoteHTTPStreamingResponse` / `RemoteSSEEventStream` (and
their iterators) and `RemoteWebSocketConnection` are the handles; they retain a
shared internal `RemoteTransportLifetimeToken`, while the run-task captures only
the driver actor and a weak reference to the token. Releasing the last handle
copy closes the channel lease, cancels the run-task, and abandons the driver's
continuation-based waiters, so the run-task completes and the driver is released
even when a consumer stops draining a stream. This is reached only through
actual handle release, never through a `channel.closeFuture` observation: the NIO
inbound iterator stays the sole authority for a clean end-of-stream versus a
Content-Length or framing truncation error, so such errors are never masked as a
clean `nil` (the earlier regression). `RemoteTransportRuns` records the same
run-tasks, so `shutdown()` of an event-loop group the transport owns closes the
channels, abandons the parked drivers and waits for every run-task to end before
`shutdownGracefully()`: a run-task that outlived the group would deliver its
scoped channel teardown to a loop that already shut down, which SwiftNIO logs
today and treats as a forced crash in future versions. The default initializer
borrows the process-wide group, which is never shut down, so the waiting applies
only to an owned group. Every transport-side channel close also goes through
`RemoteTransportCloseGate`, which the shutdown of an owned group seals just
before `shutdownGracefully()`: the group closes what is left of its own channels,
and a late handle or a cancelled opener can no longer schedule a close on a loop
that has stopped. The gate of the process-wide group is never sealed, so a
channel that is still connecting is aborted there exactly as before.


Authentication remains intentionally separate from generation transport.
ChatGPT uses the macOS local-browser callback (including its callback listener)
and the non-macOS device-code flow; its OAuth exchanges retain their
provider-specific behavior. Anthropic retains its hosted authorization-code
flow and OAuth exchange behavior. These Auth/Callback-only differences may use
platform APIs where required, but must not change provider IDs, wire event
handling, credential persistence, backend selection semantics, or the common
generation transport.

## Target Layout

The root product surface is intentionally simplified: interactive setup now
belongs to `ZenCODECore`, and the former `ZenCODESetup` product/target has been
removed as an explicit migration.

The runtime is its own target and library product, `ZenCODERuntime`
(`Sources/ZenCODERuntime`): `Agent`, `Chat`, `Context`, `Features`,
`FileChanges`, `Memory`, `Models`, `Presentation`, `Remote`, `Runtime`
(`Configuration`, `IO`, `Sessions`), `Skills`, `Statistics`, `Support`,
`Telegram`, `Tools`, and `Voice`. `ZenCODECore` (`Sources/ZenCODECore`) keeps
the interfaces and the CLI composition over it: `TUI`, `Setup`, ACP,
`ChannelCommands`, and `Runtime/Launcher`
(`AgentRuntimeLauncher`, `ZenCODEHeadlessRunner`, `ZenCODETelegramRunner`, and
their process and protocol files). `ZenCODECore` depends on `ZenCODERuntime`
and re-exports it with `@_exported import ZenCODERuntime`
(`ZenCODERuntimeReexport.swift`), so the product `ZenCODECore` is unchanged
for `zen`, the tests, and a host app such as `Sources/ZenApp`, which keeps
importing `ZenCODECore` for the terminal types it uses. The migration is
additive: no public symbol changed name, signature, isolation, or the module
its importers see it through. Inside `ZenCODECore`, every file that uses the
runtime imports `ZenCODERuntime` explicitly (`MemberImportVisibility`); the
runtime symbols that `ZenCODECore` uses and no integrator does are `package`,
never `public`, so the public surface did not grow. A few files changed side
at the split, each because of the direction of the dependency: the
terminal-text primitives, the task-graph layout, and the inline rows of the
sub-agent overview went down to `Presentation/Terminal` (the Telegram channel
reads them); `ZenCODEPromptFile` went down to `Runtime/Configuration`, the
public `JSONValue` ACP helpers (`ACPJSONValueSupport.swift`) to `Support`,
`AgentProfileBindingReconciler` to `Agent/Settings/Resolution`, and
`SetupManifestBaseline` to `Support/Storage`; the channel-neutral `local.exec`
policy (`LocalExecPermissionPolicy`) stays in `Tools/Permissions/LocalExec`,
while the terminal's consent adapter (`LocalExecPermissionAuthorizer`,
`TerminalConsentHost`, `TerminalConsentInputOwnership`) and
`TerminalWorkspaceToolAccessStore` went up to `TUI/Permissions`. Test
files that use runtime internals add `@testable import ZenCODERuntime` next to
`@testable import ZenCODECore`.

Within `ZenCODERuntime`, the internal `DirectToolRuntimeBackend` refinement
in `Agent/Runtime` shares forwarding for three remote clients without changing
`AgentRuntimeBackend`, concrete public APIs, external defaults, or ownership;
Anthropic retains its overhead-invalidation overrides. The internal
`TerminalSelection` helper in `Tools/Selection` shares tool/skill selection syntax
and Unicode lookup normalization, leaving domain-specific resolvers and errors
separate. `LeasedSessionRuntimeBackend`, also in `Agent/Runtime` and refining
`DirectToolRuntimeBackend`, shares the session table of the same three clients:
the generation-fenced session leases, the leased reads and mutations, and the
session-scoped `createSessionIfNeeded` and tool-descriptor lookups; installing
and invalidating a session stay with each client. Feature record-to-bundle projection uses an internal initializer, and
status construction avoids a redundant intermediary while preserving `source`
and `isCore` overrides and permissions. The internal `ModelNamePresentation`
helper under `Presentation` owns the two identifier-to-display-name transformations
shared by setup and terminal presentation. The existing public `TerminalChat`
formatting methods remain compatibility forwarders; model identifiers, catalog
lookup, and persisted bindings are unchanged. What the terminal and the macOS
app both decide is written once as neutral public types, and each front end
keeps only the drawing: the logic carries no styling and lives in
`ZenCODERuntime`, mostly under `Presentation` (the file-change helpers under
`FileChanges`, the texts and rules of a session under `Chat`); the app consumes
it as `public` API, and the terminal turns the result into ANSI text and the app
into SwiftUI views. `ToolRenderingPolicy`, under `Presentation` and now
`public`, owns the decisions about a tool call that the terminal, the app, and
the Telegram activity rows share: which calls have no representation
(`shouldSuppressToolRendering(for:)`), which completed calls count as failed
(`toolResultIsFailure(for:result:)`, with the reading of the `exit_code:` line
of a `local.exec` result), and the compact completion detail
(`completionDetail(for:result:elapsed:)`: the elapsed time and a nonzero exit
code), so the Telegram channel applies them without a terminal type. The other
shared helpers under `Presentation` are `StatusMetricsFormatting` (the text of
the status metrics: token counts, the context window, speeds, subscription
usage, durations); `StatusLine`, with `StatusLineState`, `StatusLineFragment`,
`StatusLineRun`, and `StatusLineVoiceIndicator` (which fragments the status line
shows, in which order and when, and the text of each) over
`StatusLineGitSummary`, of which the terminal's `TerminalGitStatusSummary` is a
`public typealias`, extended there with the reading of a working tree
(`read(in:timeout:)`); `TaskPresentation` and `SubAgentPresentation` (with
`SubAgentActivity`, `StatusRole`, and `StatusSummarySegment`: the glyphs, color
roles, order, summaries, counters, and activity of the task and sub-agent
overviews); `XTermColor` and `XTermPalette`, the colors by role as xterm-256
indices in a dark and a light theme, which `TerminalStyle` turns into SGR
sequences and the app's `ZenPalette` into SwiftUI colors (so `ZenAppTheme`
depends on `ZenCODECore`); `CodeLanguage` (fence aliases, header titles, diff
fences), `CodeSyntaxProfile`, `CodeSyntaxVocabulary` (the keywords, types, and
constants of each language family), and `SyntaxTokenizer` with `SyntaxToken`,
`SyntaxTokenKind`, and `SyntaxGrammar`, the one tokenizer of source code, whose
tokens `TerminalCodeBlockRenderer` and the app's `ZenSyntaxHighlighter` only
color; `UnifiedDiffClassifier` (the kind of each line of a patch, hunk by hunk);
`MarkdownPresentation`, `PathPresentation` (the `~` abbreviation of the home
directory), `TextSafety`, and `PromptKeyHint`. Beside them,
`FileChangeLineDiff`, `FileChangeDiffRow`, `FileChangePresentationText`, and
`FileChangeArtifactDiff` serve the file changes, and, under `Chat`,
`ChatConsentText`, the messages of `SharedChatMentionParser` and
`ChatSessionNoticeText`,
`ChatCommandRegistry.refusalMessageDuringGeneration(forLine:context:)`, and
`ChatMemoryBrowser.delete(ifUnchanged:proceed:)`, which compares the raw content
of the entry, serve the sessions of both. `ThinkingMarkdownSource`,
also public under `Presentation`, prepares the reasoning Markdown shared by
the terminal and macOS app. It keeps balanced Markdown delimiters intact and
separates adjacent bold ChatGPT titles (`**First****Second**`) as the stream
grows, so both renderers preserve the emphasis without showing the joined
`****` marker run. `TerminalMarkdownStreamFormatter` uses it for thinking
formatting when `removesUnbalancedStrongMarkers` is set; ZenApp normalizes the
source before drawing `ZenThoughtView` in the conversation and sub-agent views.
The app also reuses the
terminal's public `TerminalSubAgentSnapshotMailbox` (with
`TerminalSubAgentLifecycle`, `TerminalSubAgentReloadKey`, and
`follow(_:updateInterval:sleep:apply:)`) to follow a sub-agent,
`TerminalGitStatusSummary.read(in:timeout:)` for the git summary of
its status bar, `ToolMutationClassifier.mayChangeWorkingTree(_:)` to read it
again after a tool, and
`ChannelFeatureCommand` and `ChannelCronCommand` for `/feature` and `/cron`, and
`ChannelCommandCompletion` for the suggestions of its composer, the completion
of slash commands, their arguments, and live mentions that the terminal's prompt
editor also runs (the terminal offers the terminal-only arguments too).

| Area | Intended responsibility and directory layout |
| --- | --- |
| `Sources/ToolCore` | Dependency-light wire, descriptor, environment, compatibility, and declarative tool-presentation types used by lower-level process/transport modules. It contains no registry or presentation policy keyed by tool name and does not contain Xcode- or Figma-specific request or workspace behavior. |
| `Sources/FeatureKit` | Feature contracts, schemas, process protocol, runner support, and shared process-tree supervision/TERM→KILL escalation; depends on `ToolCore`. `Process/FeatureReadOnlyGit.swift` is the one way git is read without consent and outside the sandbox (the `git.*` tools, the git summary of the status bar, the turn's file changes, and the memory work-state note): it starts no program chosen by the configuration or the files of a repository. `Setup/` is the one-shot local sign-in page of the GitHub, GitLab, Jira, and Figma features: `FeatureSetupFlow` holds the platform-neutral routing and security rules (form token, Host/Origin checks, request limit, timeout), `FeatureSetupServer` runs them on a `FeatureSetupTransport` (the Network framework one, macOS only, is here), and each feature supplies its page, its validation, and its wording. `Storage/` writes the owner-only files of a feature (`FeaturePrivateFile`) and derives its project key (`FeatureProjectKey`, which must stay equal to the host's `ProjectStorageKey`); `REST/` holds the HTTP exchange, JSON access, and text helpers of the REST features. `Process/` owns the lifecycle primitives both one-shot and persistent feature processes reuse: a race-safe typed one-shot signal (exit observation and termination requests), descriptor helpers (idempotent SIGPIPE ignore, non-blocking switches, quiet close), and a bounded SIGTERM→grace→SIGKILL escalator with cancellation-aware exit waits, so `FeatureProcessRunner` and `FeaturePersistentProcess` retain orchestration and JSON-lines protocol responsibilities without duplicating low-level state machines. `Network/` owns the policy-free network primitives the Web and Browser features share: `FeatureIPAddress` parsing (canonical dotted quad, WHATWG/`inet_aton` IPv4 literal forms and "ends in a number", `inet_pton` IPv6, IPv4 embedded in compatible, mapped, 6to4, or NAT64 form) and the public/loopback/non-public classification, the `getaddrinfo` `FeatureSystemHostResolver` with neutral errors, the generic `FeatureSingleResumeBox`, the cancellation-aware `FeatureBlockingOperation.run` offload, the host normalization those primitives expect (`FeatureIPAddress.normalizedHost`), and `FeatureURLRedaction`, the diagnostic form of a URL both features report (credentials and fragment dropped, sensitive query values masked, `data:`/`blob:` and unparseable URLs redacted; each feature bounds the length of the result its own way). It contains no policy: URL schemes, which host names may be contacted (the access policy over names such as `localhost` or `.local`, which `FeatureIPAddress` never classifies), what loopback means, and user-facing errors stay in each feature. The one name-level rule it encodes is resolution, not access: `FeatureSystemHostResolver` still resolves `localhost` and any `.localhost` name to `127.0.0.1` and `::1` per RFC 6761, without asking the platform resolver. Every `FeatureTool` owns and publishes its explicit `ToolPresentationDefinition`; `--list-tools` requires the same contract for generated and bundled features. `Schema/FeaturePersistentEvent.swift` adds the additive `FeaturePersistentEvent` line a persistent feature process can emit (`FeaturePersistentService.emit(_:)`, which a feature calls only for a host that declared `hostAcceptsEvents`) and the `FeaturePersistentProcessEvent` that `FeaturePersistentProcess` reports to its `eventHandler`; `Runner/FeaturePersistentOutput.swift` writes responses and events through one locked writer, one line per write. Outputs may conform to `FeatureInvocationAttachmentProviding` to add validated local images to the model's multimodal tool context. |
| `Sources/FeatureMCPBridgeKit` | Generic MCP feature integration, configuration, transports, execution, injectable local-transport policy hooks, the generic classification of MCP permission failures that the host and every connector share (`MCPClientError.indicatesPermissionDenied`), and typed shared MCP pump/transport units. The HTTP transport authenticates only with the configured headers. Local stdout, stderr, and diagnostics all drain through one bounded `MCPStreamPump` with a single cancellation/EOF/policy-stop/read-failure contract; per-stream differences are expressed as typed handlers, line framing is owned by a bounded accumulator, and the former single stream-handling file is decomposed into focused readers, stdio events, message routing, transport policy, process lifecycle, and logging units so no file combines pumping, diagnostic policy, JSON-RPC routing, and pending-response completion. It has no Xcode- or Figma-specific endpoint, reachability, or workspace behavior; optional feature packages own those policies. |
| `Sources/Features/FigmaTools` | Standalone Figma feature package installable on macOS and Linux. It talks to the Figma cloud REST API (`api.figma.com`) directly — no Figma desktop app and no MCP bridge — and owns the sign-in flow (`figma.login` and `figma-tools-feature --login`), a one-shot local page bound to `127.0.0.1` and opened in the system browser, that verifies and stores the personal access token in the support directory. The page runs on the `Setup/` server of `FeatureKit`, with its own SwiftNIO transport on Linux; the REST client, credential store, and renderers are platform-neutral too. |
| `Sources/Features/ConfluenceTools` | Standalone read-only Confluence Cloud feature package (`confluence-tools`, product `confluence-tools-feature`) installable on macOS and Linux, exposing eight `confluence.*` tools with one-shot invocations. It owns its whole integration and shares no code with the Jira package: `Configuration/` is a read-only adapter for the Atlassian site, email, and API token that the Jira tools store (`jira.json` and `jira/credentials/<account>.token` in the support directory, same account and file-name derivation) and never creates, changes, or deletes them; `REST/` holds the `ConfluenceRESTService` actor, which sends only Basic-authenticated `GET` requests over HTTPS to allowlisted paths of the configured origin (REST API v2 for documents, v1 `/wiki/rest/api/search` for CQL) through an ephemeral `URLSession` that follows no redirect, validates cursors and next links instead of following them, and reports HTTP and network failures with local wording only, never with text from a response; `Rendering/` converts Atlassian Document Format into bounded Markdown, describing macros and unknown nodes instead of executing them, and marks every result as external documentation; `Tools/` declares the tools. JSON from Confluence is decoded only below a fixed nesting depth. It declares a package-local test target (`ConfluenceToolsTests`, Swift Testing) that uses a simulated HTTP transport and UUID-named temporary support directories, so it needs no network and no credentials; `Scripts/ci-standalone-feature.sh` and `Scripts/test-all.sh` run it because the package declares it. It keeps no index or cache and does not touch the project memory. |
| `Sources/Features/XcodeTools` | Standalone macOS-only `xcode-tools-feature` package. Its package-local `XcodeToolsFeature` library owns MCP configuration and policy, compatibility normalization, workspace selection, discovery, execution, presentation, and error mapping; its thin executable delegates to that private implementation. The package depends only on the root's generic `FeatureKit`, `ToolCore`, and `FeatureMCPBridgeKit` products. |
| `Sources/Features/BrowserTools/Sources/BrowserToolsFeature` | `BrowserToolsFeature` library target owned by the standalone Browser package: the opt-in Chrome/CDP Browser runtime, direct URL policy plus a per-invocation Fetch/DNS request guard (both built on FeatureKit's address classification and system resolver; Browser keeps its loopback capability, `.local` names, and fail-closed ambiguous numeric hosts), persistent page handles, fixed viewport presets, scoped state reset, bounded semantic observations, snapshot-bound DOM/computed-CSS inspection, page and element wait/assertions, guarded interactions, redacted/filterable network diagnostics, decoded-pixel screenshot comparison with Browser-owned diff artifacts, and PNG/PDF artifacts. It denies downloads fail-closed, must not enable Browser in a default agent profile, and must not expose raw CDP/JavaScript evaluation or selectors to the model. The request guard is not a persistent network sandbox: pages may keep running between one-shot feature invocations, so durable isolation requires a separate browser guardian/proxy or host firewall boundary. |
| `Sources/Features/BrowserTools/Sources/browser-tools-feature` | Thin `browser-tools-feature` executable target that delegates to `BrowserToolsFeatureRunner`. |
| `Sources/Features/GPTLiveTools` | Standalone macOS-only `gpt-live-tools` package: the media of a `/live` call (WebRTC microphone, playback, and screen video) behind the `live.call` service. It offers no tool to the model. |
| `Sources/Features/MacosTools` | Standalone macOS-only `macos-tools-feature` package (`macos-tools`): the personal app tools under `macos.*` (calendar, reminders, contacts, mail, messages, notes, photos, permissions), screen sharing (`macos.screen`), drawing on the screen (`macos.draw`: arrows, shapes, and text on a transparent overlay that takes no input; its windows belong to a helper process, the same executable started with `--desktop-internal-draw-overlay`, because an `NSApplication` in the `--serve` process would let AppKit stop the run loop the feature lives on), and desktop control through the typed tool `macos.run`: permission/system inspection, app and window enumeration (`list_apps`, `list_windows`, `list_elements`, and `read_text` are paged with `offset`/`next_offset` through the pure `DesktopListPaging`, which also cuts the entries of a response at an 8,000-character budget, `DesktopSafetyPolicy.maximumListPayloadCharacters`, because the runtime truncates a tool output at 12,000; `list_apps` shows regular apps by default and filters by `query`, `DesktopAppListing`; `read_text` visits all elements, including frameless ones, and emits compact, bounded, deduplicated texts through the pure `DesktopTextReading`), Accessibility element actions (`list_elements` returns the compact projection of `DesktopElementPolicy.compact` unless `include_details` is set; projected elements and window titles are bounded by their measured JSON size without changing the integral AX attributes used by queries, selectors, window anchors, refs, and fingerprints (whose reserved control bytes are escaped); `press_element`, `focus_element`, `set_value`, and `click`/`type_text` by `element_ref`, `query`, or exact `identifier`, which work without images; an `element_ref` whose element moved in its window is relocated only on a single role-and-fingerprint match in a complete visit of that same window, `DesktopElementReference.relocation`), a `batch` action that runs up to 20 steps in order through `DesktopController.execute`, so each step keeps its own validation and the host-app protection (pure `DesktopBatchPolicy`: action and batch safety policy validated before any runs, each step's own arguments validated when it runs, selector inheritance, a 60-second time budget including `activate_app` and `wait_for`, and the 8,000-character budget for the step results), a `wait_for` action that polls every 0.25 s until an app is frontmost or a window or element is present or gone (pure `DesktopWaitPolicy`: validation of the condition and selectors, the satisfied / not yet / undecidable decision, in which an absence is never confirmed by an incomplete visit, and the texts of its errors; allowed in a `batch`, estimated at its `timeout`), one read of the frontmost app for every report and default (`DesktopController.currentFrontmost()`: the focused application of Accessibility, else `NSWorkspace`, which can be stale in the one-shot worker, chosen by the pure `DesktopFrontmostPolicy`; `activate_app` waits for it and for the app's windows to be in front, `DesktopActivationPolicy`, and reports a disagreement of the sources in a note instead of an error), PNG screenshots attached to the model's multimodal tool context (`screenshot` and `zoom` can capture an element's frame clipped to its display, `DesktopScreenshotGeometry.elementRegion`, and an omitted screenshot scope is selected by the pure `DesktopScreenshotScope`, whose automatic window excludes the app hosting zen; models that cannot view images do not see them; when the runtime has to remove them, for a provider that rejects images, it replaces them with a text notice), pointer/keyboard/clipboard input that reports the element it reached, and app/window management through AppKit, Accessibility, and Quartz. Keyboard and element input into the app that hosts the zen session (the nearest regular-app ancestor, else the single running regular app with the inherited `__CFBundleIdentifier`, `DesktopHostApplication`), including `click` by `element_ref` or `query` and `close_window` on its windows, is refused unless its `pid`, its `bundle_id`, or its exact `app_name` selects it (`DesktopHostInputPolicy`); the host-app protection is not a consent prompt, so full access does not lift it. It must never execute caller-supplied shell or AppleScript code, is a default tool only of the recommended Assistant profile, and requires Screen Recording plus Accessibility consent (`action=permissions` first). Actions that can run code or end processes (`open` of anything but a plain http/https URL, launching from an app path, `terminate_app`, and `type_text` whose text has a line break or another control character than tab) are what the preflight of `macos.run` asks consent for (`DesktopConsentPolicy`; text with only line breaks follows the `local.exec` policy); because the consent is decided from the top-level `action` and its arguments, `batch` accepts in its steps only a closed allowlist that excludes every gated action and shape (`open`, `launch_app`, `terminate_app`, `activate_app` with `launch_if_needed=true`, `type_text` with a line break or another control character than tab), plus `press_key`, `screenshot`, `zoom`, `request_permissions`, and a nested `batch`; the feature runs `/usr/bin/open` and `screencapture` from `/` so URL-looking targets cannot resolve to workspace files. `isInstalledOnLinux` is `false` because the platform integration does not exist there. |
| `Sources/LocalToolsSupport` | Reusable local file, search, text, and patch tooling. It also implements the core `search.glob`, `search.grep`, and `search.locate` tools, which run in-process on macOS and Linux and replace the retired `search-tools` optional package (see the `search-tools` migration under Compatibility Contract). |
| `Sources/ZenCODERuntime/Memory/Engine` | Internal memory implementation area within the `ZenCODERuntime` target; it is not a separate Foundation-only module or public product. It is an MIT-licensed independent Swift implementation of the memory architecture of `1jehuang/jcode`, attributed in `THIRD_PARTY_NOTICES.md`. It owns the memory graph, typed edges, lexical retrieval through a pluggable `MemoryIndex` protocol (default `BM25MemoryIndex`; its batch `search(queries:…)` requirement has a default implementation that searches query by query, and the BM25 index implements it by building the corpus once per retrieval through the transient `MemoryLexicalCorpus`, whose per-entry tokenizations are kept by the bounded in-process `MemoryTokenizationCache`), optional semantic retrieval through a pluggable `EmbeddingProvider` (normalised score fusion by default, reciprocal-rank fusion selectable, applied only when one is present), a breadth-first cascade with depth decay (available but off by default: `maxDepth` 0), the confidence lifecycle, persistence (the graph JSON plus, from graph version 4, a binary vectors file with binary16 components bound to their entries by an FNV-1a fingerprint; an entry may record its `author`, the `name` of the profile that wrote it, which alone decides the profiles that see it, see [memory.md](memory.md#ownership)), and embedding provider protocols. The graph, BM25 path, default selectors, and persistence — including the hand-written binary16 conversion and the fingerprint — remain dependency-free; the opt-in OpenAI-compatible embedding adapter and ZenCODE diagnostic seams live in the same implementation-private target and are not installed when a store opens. Retrieval is also pluggable end to end through a `MemoryQueryAnalyzer` (default `DirectMemoryQueryAnalyzer`, which uses the prompt verbatim as the query), a `MemorySelector` (default `TopScoreMemorySelector`) and a `MemoryContextFormatter` (default `BulletMemoryContextFormatter`); every default is dependency-free and makes no network call. The engine additionally exposes `context(for:)` (a ready-to-inject memory block); opening a product store never installs a network-backed component or makes a generation request. `ZenCODERuntime` wires automatic recall through its `MemoryTurnCoordinator`: it calls the store's `context(for:scope:)` inline before every turn and is on by default over the dependency-free BM25 path (no second LLM call — the formatted block rides the turn's own outgoing request). Durable entries are read and written explicitly by the main model through the five `memory.*` tools (`memory.read` / `memory.search` / `memory.write` / `memory.update` / `memory.archive`), guided by the memory section of the system prompt (`MemoryService.toolUsagePromptSection(readOnly:)`). The `MemoryVerifier` protocol is deprecated in favour of `MemorySelector`. This source area is implementation-private within `ZenCODERuntime`, not a separate SwiftPM target or public library product. |
| `Sources/ZenPackageMetadata` | The generated bundled-feature catalog (`ZenBundledFeatureCatalog.swift` and `feature-catalog.json`) and its renderer, shared by `Scripts/GenerateFeatureCatalog.swift` and `feature.promote`. It is the only place of the root package where features are named, and it is not a public product. |
| `Sources/Features/<Feature>` | A self-contained optional SwiftPM package with its own `Package.swift`, `Sources/`, and `feature-distribution.json`, which declares its catalog record and what it asks of the host. Most have no test target; `ConfluenceTools`, `GitTools`, `GPTLiveTools`, `MacosTools`, `SwiftTools`, and `XcodeTools` declare package-local ones, which carry the tests of their own rules. It is outside the root graph; keep the entry point thin and place implementation in feature-owned support or library targets. The marker `// zencode:package-path` must immediately precede the root `.package(name: "ZenCODE", path: "../../..")` dependency so installation can rewrite only that path. |
| `Sources/ZenApp` | The standalone SwiftPM package of the ZenCODE macOS app (package `ZenApp`, product `ZenCODE`, executable target `ZenCODEApp`, plus one library product per library target, which exists only so that Xcode creates the schemes the SwiftUI previews need; see [ZenCODE for macOS](app.md)): a native SwiftUI app for macOS 26 (Liquid Glass, in the colors of the terminal UI) that replicates the terminal chat. It is a host app of the public Chat API (see [Embedding ZenCODECore in a Host App](embedding.md)) and its own composition root, `ZenAppRuntime`: one `ChatSessionHost` over the production runner for the sessions of the window, and `ZenWorkspaceWindow` holding the sessions of the app's one window (a single `Window` scene, with no tabs), possibly of different project folders, one slot per session, each on a dedicated runner (`usesDedicatedRunner`, a sibling of the host's runner), so that every session changes its model, agent, thinking level, tools, and skills without interrupting the others, and `/models` and `/think` change only their session (`persistsModelSelections: false`); the Full Access mode is per session, set on the runner of each slot. Each slot also brings a `SessionToolHost` of its session (`ChatSlotDescriptor.sessionToolHost`, run by its `ZenSessionGuide`), so a session whose tool selection has `sessions` guides other sessions of the window (see [Session Tools](#session-tools)). Live voice is one `VoiceModeSession` for the app (see *Live voice* under the Compatibility Contract). The package has `Package.swift`, the library targets `ZenAppTheme` (the terminal palette as SwiftUI colors, read from the shared `XTermPalette`), `ZenAppMarkdown` (the Markdown renderer on swift-markdown, with code highlighting, diffs, and tables), `ZenAppSession` (the composition and the window model, without SwiftUI; `ZenProjectRegistry`, which keeps the projects the app knows and their saved sessions, from the `paths` of each `<support>/projects/<project key>/project.json`, which it writes, and the `workspacePath` of each `agents.json`, and which takes a removed project out of those files; and `ZenWorktreeClosure`, which closes a worktree: the one of a `--worktree` launch before the app quits, any other once its last session closed), `ZenAppTranscript` (the conversation views), `ZenAppControls` (composer, status bar, consent sheet, and menus), and the `ZenCODEApp` executable target (the app shell, with the Worktree window that asks how to close a worktree, and the opening of the folders macOS hands to the running app). It has no test target: the CI job `macos` builds it with `swift build --package-path Sources/ZenApp`. It sits outside the root graph, which declares none of its products or targets, and it is not an optional feature. It consumes only the public products `ZenCODECore` and `ToolCore` of the root package, through the path dependency `path: "../.."`, and swift-markdown, which the root graph already resolves; the root graph and `zen` never depend on it, and root commands do not build it. On macOS only, `zen --ui` builds the package in release mode from the source checkout (the one `zen` was built from, else the installer copy in `<support>/source`) into `<support>/app` (SwiftPM scratch path `app/build`, installed executable and resource bundles in `app/current`, rebuilt when the build stamp of the running `zen` changes). It then keeps a self-contained, ad hoc signed copy of `app/current` as `/Applications/ZenCODE.app` (bundle identifier `com.zencode.app`, `LSMultipleInstancesProhibited`, icon written by the app itself with `ZenCODE --write-app-icon PATH`, and the build stamp in its `Info.plist`, so it is renewed when missing or of another build; a bundle with another identifier is never replaced) and opens it through LaunchServices (`ZenAppWorkspaceLauncher`): an app that is not running is started with the forwarded options, the workspace, and the terminal's environment, while a running one is handed the workspace folder, which reaches `ZenAppDelegate.application(_:open:)`. When the bundle cannot be used (a support directory other than `~/.zencode`, or a bundle that cannot be added or replaced), `zen` starts `app/current/ZenCODE` as a detached process instead (`ZenAppProcessLauncher`), one instance per run. The install lock covers the build, the install, and the opening. The app run from its bundle sends its output to `<support>/app/ZenCODE.log` and, opened without `--working-directory`, shows its projects and opens no session. The root package knows the app only by its package path, its product name, its bundle identifier, and its install and log locations (`Support/App`, compiled only on macOS), so the root graph still has no build dependency on it. Inside the package, `ZenAppTheme` depends on no other target of the package (only on `ZenCODECore`, for `XTermPalette`), `ZenAppMarkdown`, `ZenAppTranscript`, and `ZenAppControls` depend on `ZenAppTheme`, `ZenAppSession` on no other target of the package, and only `ZenCODEApp` depends on all of them. |
| `Sources/ZenCODERuntime` | The shared runtime, target and library product `ZenCODERuntime`. Runtime domains: `Agent`, `Remote`, `Tools`, `Features`, `Context`, `Memory`, `FileChanges`, `Chat`, `Models`, `Presentation`, `Runtime` (`Configuration`, `IO`, `SessionLink`, `Sessions`), `Skills`, `Telegram`, `Voice`, and `Support`. It depends on no file of `ZenCODECore`: the terminal UI, setup, ACP, and `Runtime/Launcher` are never reached from it. The live models have a client in `Remote/Realtime` and a link, a controller and audio devices in `Voice/Realtime` and `Voice/Mode` (see *Live voice* under the Compatibility Contract). `Runtime/SessionLink` is the local channel between two `zen` processes (see [Session Tools](#session-tools)). The `Memory` domain is an async facade over the internal `Memory/Engine` implementation: `MemoryGraphLocation`, `MemoryGraphStore`, `MemoryService`, and the automatic-recall pipeline (`MemoryTurnCoordinator`, `MemoryTurnContext`, `MemoryAutomationSettings`). `MemoryService+Documents.swift` is removed. ZenCODERuntime exposes its own public DTOs (re-exported by ZenCODECore) (`MemoryEntry`, `MemoryScope`, `MemoryCategory` under `Models`) that preserve the 1.1.x contract (`id: UUID`, `Hashable`, journal-shaped scope); the internal engine implementation keeps its graph types hidden behind the facade. |
| `Sources/ZenCODECore` | Target and library product `ZenCODECore`: the terminal UI (`TUI`), the interactive setup (`Setup`), ACP, the CLI composition (`Runtime/Launcher`), and `ChannelCommands`, the terminal commands a channel without a terminal runs on the session controller and its interaction host (`ChannelFeatureCommand`, which the macOS app runs for `/feature` over the terminal's feature renderers and prompts, and `ChannelCronCommand`, which it runs for `/cron` over the terminal's crontab parsing, validations, and reports; and `ChannelCommandCompletion`, the completion of slash commands, their arguments, and live mentions, which the terminal's prompt editor and the app's composer both project into their own suggestion rows), over `ZenCODERuntime`, which it depends on and re-exports (`ZenCODERuntimeReexport.swift`), so its importers see the whole public API of the runtime unchanged. Every file that uses the runtime imports `ZenCODERuntime` explicitly; the runtime symbols these areas use are `package`. |
| `Sources/ZenCODERuntime/Tools/Direct/SubAgents` | Delegated-agent lifecycle and dispatch. `agent.create` requires an explicit configured profile and normally derives the child tool grant from that profile. Every session delegates by profile name, and the `profile` must be associated with the delegator's own project wherever the item works; model-authored creation arguments and task metadata cannot add, remove, or replace profile tools. An optional `workingDirectory` (an existing directory equal to or inside the coordinator's) sets the directory the child works in; files, shell, git, project memory, and project-agent association follow it. When the resolved child profile is the same as the coordinator profile, the child inherits the coordinator's effective session allowlist so session-local additions and removals are preserved; only child-intrinsic skills, collaboration, and applicable task-reporting tools are added, with the profile's `readOnly` core-tool policy reapplied. Different profiles (including Reviewer and Planner) retain their own grant boundaries. Model bindings are optional: a profile without bindings inherits the main session's selected model and provider when `model` is omitted; profiles with bindings still require an explicitly authorized model reference. The one exception to the rule that model-authored arguments never change the tools of a session is the exposure of a Builder's feature: a sub-agent with the `builder` role carries a *Delegated feature development* section in its system prompt (`DirectSubAgentRuntime.delegatedFeatureDevelopmentSection`) and the ID of the session that called `agent.create` (`delegatingSessionID`) in its tool execution identity, both set by the runtime and never read from the arguments; `DirectToolExecutor+FeatureExposure.swift` lets a child with the coordinator's own profile (under a restricted grant) read the exposures of the delegating session by feature ID, so it sees the feature without names added to its allowlist and a revocation reaches it at its next call, and appends each new exposure once to an `agent.*` result of the delegating session; for a delegated Builder, `feature.scaffold`, `feature.build`, `feature.install`, and `feature.enable` also refuse a feature whose tool names, aliases, or prefixes start with the namespace of a core tool or collide with another loaded feature, and a reload drops the exposure of a feature whose loaded routing no longer passes that check, which is a check on the ordinary path and not a sandbox (see *Session exposure of Builder features* under the Compatibility Contract). A child cannot create sub-agents: it borrows only the `agent.list`, `agent.get`, and `agent.message` surface of its parent, and a delegated executor (`DirectToolExecutor.isDelegatedExecutor`: its execution context is a sub-agent's, or it borrows the parent's `agent.*` executor) neither lists nor runs `agent.create`, `agent.wait`, `agent.close`, `tasks.create`, `tasks.retry`, or `tasks.cancel` (`delegatedSurfaceOwnerToolNames`), whatever its grant, even an unrestricted (`nil`) or pattern one; a call fails with `toolNotAllowed` at the `coreCoordinationGrant` dispatch step, before the borrowed dispatch can answer. A child with no task also gets no `tasks.list`, `tasks.get`, or `tasks.update`, and its system prompt carries no *Task workflow policy*. The filter lives in `DirectToolExecutor+Descriptors.swift` and `DirectToolExecutor+Execution.swift`, not in `SubAgentToolGrant`; a root session is unchanged. A delegated executor does not have the `sessions.*` tools either (see [Session Tools](#session-tools)). `createAgents` also registers the `<agent id>_session` session of a child with no task in `SessionTaskOrchestrator` (`registerDelegatedSession`; in memory only, never in a checkpoint) from creation until close, interrupt, cancellation, or shutdown (not failure, since the backend can be reactivated), and `requireRootAccess` and the task operations refuse every task-graph or task-lifecycle mutation from it with `permissionDenied`, so it cannot open a private task graph; the orchestrator resolves no task graph for that session (it is not mapped to its root session), and its executor offers it no `tasks.*` tool anyway. |
| `Sources/ZenCODERuntime/Runtime/Sessions` | Neutral session state and persistence, including the authoritative task DAG, attempt fencing, execution scopes, atomic task-graph checkpoints, startup enumeration/recovery, the session checkpoint tree (`SessionCheckpointTree`), and the lookups of the saved sessions by session id (`TerminalSessionStore.savedSessionFiles(in:)`, `savedSession(sessionID:workingDirectory:preferringAutosaveChannel:)`, `autosavedSessionFiles(sessionID:autosaveChannel:)`, `autosavedSessionFiles(autosaveChannel:workingDirectory:)`, `deleteSavedSessionFile(_:)` in `TerminalSessionStore+Lookup.swift`: they decode only a header of each file, `TerminalSavedSessionHeader`, skip hidden and temporary files and every file that cannot be read, and rename or migrate nothing; ACP restores, lists, and deletes its saved sessions through them, since a client knows a session only by its id). Workflow-sourced graphs require sub-agent execution attempts, while coordinator tool grants remain independent of that lifecycle constraint. The orchestrator also keeps, in memory and never in a checkpoint, the registrations of delegated sessions: a session with no task can mutate no graph, and the root session owns its task graph. `resumeTaskGraph(_:workingDirectory:)` and `adoptResumableTaskGraph(_:intoSessionID:workingDirectory:)` need root access, for the source checkpoint as well when it differs from the target: a delegated session is refused with `permissionDenied`. Each registration refuses a session that already holds a role it cannot share: another delegated registration, an execution scope, or task-graph state of its own. Startup recovery is graph-specific and moves the graph into the session that is running (`SessionTaskOrchestrator.adoptResumableTaskGraph(_:intoSessionID:workingDirectory:)`, in `SessionTaskOrchestrator+ResumeAdoption.swift`): the orchestrator restores the owning session, which interrupts its persisted active attempts and blocks their tasks, activates exactly the operator-selected graph in the current session, which keeps its id, archives that session's other active graphs, and writes the graph as the current one into the current session's checkpoint first; only then does it remove the graph from the old checkpoint, deleted when nothing resumable remains while its other graphs stay. If that second write fails the graph is still resumed and at worst offered again at the next startup, never lost. The move works before the runtime session exists (the terminal, whose session creation finds the adopted graph, so `currentGraphID` is persisted before backend creation) and after it (Telegram, ACP, the app); a graph that already belongs to the session is resumed in place (`resumeTaskGraph(_:workingDirectory:)`). A negative validation persists `failed`; `tasks.retry` returns the task to `pending`, and retrying a failed attempt always claims a fresh workflow attempt through a new `agent.create(taskID:)` rather than resuming the prior agent. Separately, once a task-bound attempt completes, the agent may optionally remain in a runtime-only, non-persisted `.standby` state for conversational follow-up turns over direct messages that do not mutate the task graph; standby is bounded by a turn budget and an idle timeout, and is released when the graph becomes terminal, when a newer attempt supersedes it, or when the budget/timeout is exhausted. Standby turns are never task attempts, never reopen the completed attempt, and never change `task.activeAttemptID`. `AgentCoreSessionRunner` owns one orchestrator and injects it into every backend; its internal `AgentCoreBackendManager`, `AgentCoreSessionSnapshotStore`, and `AgentCoreAuthorizationRouter` isolate backend generations, session snapshot incarnations, and authorization lifecycle without changing the runner facade. The runner declaration itself keeps only actor state, initializers, local-exec access mode, session creation/options, and skill selection, with domain companions (`+PromptTurn`, `+SessionLifecycle`, `+SharedChat`, `+SnapshotAuthorization`, `+MCP`, `+Tasks`, `+SavedSessions`) implementing prompt-turn execution, session/backend lifecycle, shared-chat turns, snapshot/authorization routing, MCP wiring, task-graph projection, and saved-session persistence for the same actor. Direct task tools are stateless adapters and TUI/ACP code only projects or requests orchestrator-owned snapshot restoration. |
| `Sources/ZenCODERuntime/Telegram` | Telegram remote-control runtime: Bot API transport, long-polling, pairing, channel state, voice-attachment download, tool-call permission brokering, safe tool-call presentation, and the ordered per-turn progress reporter (responses, reasoning blocks, tool activity, task-graph card, and sub-agent status; `TerminalTelegramTurnActivity` shapes the texts of the reasoning, activity, and status messages). `TerminalTelegramControlService` retains lifecycle and ingress coordination; pairing, wire effects, attachments, and the command registry are separated into dedicated runtime files. It depends only on `Foundation`/`FoundationNetworking`, `ToolCore`, and neutral runtime contracts (`Agent` settings, `Agent` tool-authorization requests, `ToolCallPresentation`, voice input); it must not depend on terminal presentation types. `TelegramChannel` (`Chat/Channels/Telegram`) is the only adapter that binds this runtime to a chat session, as the Telegram channel of a slot of the `ChatSessionHost`; the TUI and ACP hand their slot to it and back through the host (`TUI/Chat/Telegram/TerminalChat+Telegram.swift`, `ACP/Telegram/ZenCODEACPBridge+TelegramCommand.swift`); `zen --telegram` (`Runtime/Launcher/ZenCODETelegramRunner.swift`, with its process handling and log in `Runtime/Launcher/ZenCODETelegramProcess.swift`) opens a `.telegram` slot that it hands to the `TelegramChannel` at startup and never takes back. |
| `Sources/ZenCODECore/ACP` | ACP protocol adaptation only: JSON-RPC routing, parsing, lifecycle, and event encoding. Tool-call updates are wire-normalized here: the ACP `kind` of a call is what the call does, as ACP v1 names it, the same for every client (`ACPToolKind`, the one rule shared by the `tool_call` and its completion: `edit`, `delete`, or `move` for a change of project files that names their locations, `read`, `search`, `execute`, or `fetch` from the presentation the tool declares, and `other` for everything else; Xcode draws a label of its own for every kind other than `other` and ignores the title, which is accepted to follow the standard), and `locations` are absolute paths resolved against the session workspace rather than the agent process directory. Each execution of a sub-agent is one `tool_call` updated in place until its final state, with its tools, comments, shared-chat messages, and answer (`Updates/ACPSubAgentRowPresentation.swift`, `ACPSubAgentActivity.swift`, and `ACPSubAgentObserver.swift`); only its calls that change files or ask a permission have a row of their own. `ACP/Telegram` holds `ACPSessionChannelHooks`, the composition and the environment of the turns the Telegram channel runs on an ACP slot, the collection of the attach notices for the reply to `/telegram on`, and the `/telegram` command itself (`ZenCODEACPBridge+TelegramCommand.swift`). The history replay of ACP v1's `session/load` (`replaySessionHistory`; its `session/resume` replays nothing, while v2's replays on request, see [ACP protocol versions](#acp-protocol-versions)) renders the log entries rebuilt from the runtime history (`ChatTurnEntry.kinds(fromTranscript:)`), each prompt as the operator typed it. A `session/prompt` turn runs in phases (prepare, route, execute, settle; `Routing/ZenCODEACPBridge+Prompt.swift` and `+PromptExecution.swift`), each of its exits that answers a stop reason publishes the turn's final task-graph plan and writes the reply before releasing the reservation, an `@name` at the start of a prompt addresses the live chat and never changes the agent of the session, which is the one it was opened with (`Routing/ZenCODEACPBridge+AgentProfiles.swift`), and `/skills` is answered off the model (`Routing/ZenCODEACPBridge+SkillsCommand.swift`): a bare line answers the numbered installed catalog with the selected rows ticked and the shared usage line, since an ACP slot's interaction host offers consent only and the terminal's menu is not available, every line with arguments runs the shared command (`all`, `none`, a name, a number, `install`, `uninstall`), the selection it applies is what the following turns run (`effectiveAgentSkills(sessionID:selectedAgent:)`, which is also what the ACP slot's Telegram channel applies), and it is written into the saved session and adopted by `session/load` when it is not the one the agent declares, the attachments of a prompt are typed by the `mimeType` or name they declare and are read off the actor, bounded in size, and confined to the session workspace and the system temporary directories (`Routing/ZenCODEACPBridge+Attachments.swift`), a lifecycle request fenced by a `session/close` answers `-32602` while a `shutdown` stays silent, and the id a `session/load`/`session/resume` opens is claimed before its first suspension (`sessionRestores`, `Coordinator/ZenCODEACPBridge.swift`) so two restores of one id never open two incarnations; `session/new` and the restore of a session that is not live share the opening of the new incarnation, the install of its MCP servers (`installACPProvidedMCPServers`, `Lifecycle/ZenCODEACPBridge+SessionMCPServers.swift`: a server whose normalized id, `DirectMCPToolRuntime.externalServerID(for:)`, is that of a feature loaded in the injected `SwiftFeatureRuntime` is not installed, whatever the session's own tool grant selects, because the feature is the integration's only connection; the session is granted that feature's tool names instead, exactly those a profile selecting `feature:<id>` gets from `TerminalToolSelectionCatalog`, computed on the statuses of that runtime and added where the descriptors of the installed servers are, in `sessionBaseAllowedToolNames`; a server with no loaded feature of its id is installed, and the comparison is by id only, with no integration named in the core), and the cleanup of both on failure (`withNewIncarnation`, `Lifecycle/ZenCODEACPBridge+Lifecycle.swift`). The bridge saves each session as a saved session of its project at the end of every turn, under a project-wide save lock and checking that the name is still its own, restores it in `session/load` and `session/resume` of a session that is not live, and deletes it in `session/delete` (`Lifecycle/ZenCODEACPBridge+SessionPersistence.swift`), and lists the saved sessions in `session/list` (`Lifecycle/ZenCODEACPBridge+SessionList.swift`), through `TerminalSessionStore` in `Runtime/Sessions`. |
| `Sources/ZenCODERuntime/Chat` | Channel-neutral chat-session layer consumed by `TUI`, ACP, the headless runner and the Telegram runner in `Runtime/Launcher`, and a host app through its public API (see [Embedding ZenCODECore in a Host App](embedding.md)); the headless runner composes its session configuration and prompt skills from a controller and does not instantiate `TerminalChat`. The layer contains no terminal, ACP, or JSONL types: the layout helpers that `Chat/Channels/Telegram` reads live with the runtime in `Presentation/Terminal` (see the note on the Telegram channel in the `Sources/ZenCODECore/TUI` row). `ChatSessionController` (one per session, isolated to the `ChatSessionActor` global actor) runs the turn pipeline: the purpose-specific coordinator tools from the single `ChatTurnPurpose` table, `/plan` finalization and `/goal` continuation, the bounded session transcript, file-change tracking (`TurnFileChangeCoordinator`, `SessionFileArtifactHistory`), and the mapping of runtime events onto a `ChatSessionPresenter`, which a channel may bind to one request (ACP prompts). `ChatSessionStateStore` keeps the transient command state and the turn fence under one lock, so a channel in another isolation domain can check its own fences and update that state in one synchronous step, and `cancelActiveTurn` fences a turn that is still unwinding. The controller also owns the session operations (`ChatSessionController+Sessions.swift`: new, save, save under a name, list, delete, and compact; `+SessionRestore.swift`: load and restore from a checkpoint) and the selections (`+ModelSelection.swift`: initial model and model; `+ThinkingSelection.swift`: thinking level; `+AgentSelection.swift`: agent and the project's agents; `+ToolSelection.swift`: tools; `+SkillSelection.swift`: skills with install and uninstall; `+SessionRecreation.swift`: the runtime session recreated for the selection; `+WorkspaceAccess.swift`: the workspace-folder access request that follows an agent or tool selection; `+Selection.swift` keeps the session state and the steps that apply the selection to the runtime session), and composes the session configuration and system prompt from them (`+Composition.swift`). `+RealtimeVoice.swift` attaches the live voice link of a live model and presents its voice turns as chat turns, with their transcript, artifacts, file-change summary and plan progress (see *Live voice* under the Compatibility Contract). The startup offer of the task graphs that earlier sessions left incomplete is one shared flow, `ChatSessionController.offerResumableTaskGraphs(choiceHost:)` (`+ResumeTaskGraph.swift`), used by the terminal, Telegram, ACP (with a session-scoped `elicitation/create` form only when the client advertises `elicitation.form`), and the macOS app: it lists the resumable graphs of the project without those of its own session and of the sessions another slot of the host runs (`ChatSessionHost.liveSessionIDs()`), asks for the resume, the deletion, or a fresh start through the `ChatInteractionHost` menus, moves the chosen graph into the controller's session with `ChatSessionManagementRuntime.adoptResumableTaskGraph(_:intoSessionID:workingDirectory:)` (the session keeps its id), and returns its notices for the channel to present when it is ready (`presentSessionNotices(_:)`). A channel without a multiple-choice menu deletes every listed graph. A channel gives it a `ChatSessionEnvironment`, the immutable launch facts read once from `AgentConfiguration` (hosted models and agent profiles, explicit and launch model, launch agent, tool-round and output limits, app mode, initial skills, feature runtime), so Chat never reads environment variables, the current directory, or the terminal. The operations run on `ChatSessionManagementRuntime`, the wider runtime contract that `AgentCoreSessionRunner` implements (session create, restore, reset, rebuild, and compaction, model preload, live voice attachment, prompt-skill selection, task graphs, tool descriptors) next to the turn-only `ChatSessionRuntime`. A `choose…` operation asks the host for a menu and, without the matching capability, returns the non-interactive output of its command instead; a `select…` operation applies a choice. Results reach the channel as `ChatSessionNotice` values, through `ChatSessionPresenter.presentSessionNotice` as they happen or in the `ChatSelectionOutcome` and `ChatSessionOperationOutcome` that an operation returns, and `ChatSessionNoticeText` is the exact text the terminal writes for each; the selection and the saved-session link (`ChatSessionState`) are mirrored to the channel through `presentSessionStateChanged`. A channel's own steps between the runtime steps of an operation (status bar, panel suggestions, response-language lock) and the response-language section of its prompt go through the weakly held `ChatSessionChannelHooks`, whose steps of a session replacement and of a compaction are one `incarnationDidChange(reason:)` with a `ChatIncarnationChange`. `ChatModelCatalog` (`Chat/Models`) lists, searches, and validates the models, resolves the thinking level and the default model, and saves a choice as the global default unless the channel supplies `hostedModels`; the terminal and ACP share it, while ACP keeps its epochs, fences, reconfiguration with rollback, and prompt composition. `ChatInteractionHost` declares `ChatChannelCapabilities` (tool consent, serial consent dialogs, single choice, multiple choice, focused multiple choice, text input, live file artifacts, external open, attachment picker, client-owned approvals); its public additions are source-compatible, each with a default: `chooseManyWithFocus(…)` (default `nil`, returning a `ChatFocusedChoice` with the ticked items and the confirmed one), `requestWorkspaceAccess(_:)` (default grants, taking a `ChatWorkspaceAccessRequest`), `openExternal(_:)` (default throws, taking a `ChatOpenTarget`), `pickAttachment(startingAt:)` (default `nil`), `pickAttachments(startingAt:)` (default: the single file of `pickAttachment(startingAt:)`), and `ChatChoiceItem.group` and `isCurrent`. The terminal host declares menus, text input, external open, and the attachment picker only when stdin or `/dev/tty` is an interactive terminal, and the headless host offers nothing. `ChatToolConsentAuthorizer` is the single consent policy behind `LocalExecPermissionAuthorizer` and `ACPPermissionBroker`, and refuses gated tools with a diagnostic when the host offers no consent. The controller also resolves and runs the shared slash commands (`Chat/Commands`: `ChatCommandRegistry`, `ChatCommandFence`, `ChatPlanningCommandPolicy`; `handleCommandLine(_:context:)`) and owns the task-graph observer and the sub-agent refresh that publish the semantic overviews of `Chat/Contracts/ChatOverviewState.swift`; `Chat/Queue` holds the bounded prompt queue (`ChatPromptQueue`). `+SpokenRequests.swift` runs what is asked for by voice in a live call, with `ChatRunningTurn.swift`, the turn that runs and the requests it was handed (see *Live calls* under the Compatibility Contract). `Chat/SessionTools` holds what the hosts of the `sessions.*` tools share (see [Session Tools](#session-tools)). `Chat/Channels/Telegram` holds the Telegram channel (`TelegramChannel`, its `TelegramChannelPresenter`, and `TelegramChannelRegistry`), which the slot owns and which implements the generic single and multiple choice menus of `ChatInteractionHost` as inline buttons, one menu at a time and the others in order, so the controller's menus show in the linked chat instead of answering with the non-interactive output of their command; the controller presents through the slot's `ChatSlotPresenter` and the observers (`ChatSessionObserver`, through the internal `ChatObservedPresenter` of `Chat/Contracts`). `Chat/Contracts/SharedChatMentionParser.swift` parses and sanitizes live `@mentions` for every channel, with the wording of its refusals in `SharedChatMentionParser+Messages.swift` (as `ChatSessionNoticeText+Channels.swift` holds the `/telegram` and prompt-queue texts that Telegram, the terminal, and the app show alike, each adding its own line ending), and `Chat/Contracts/SharedChatMessageLabel.swift` builds the route label of a live message for every channel that shows one (the terminal reader and the macOS app; the terminal's `sharedChatIncomingCardRoute` forwards to it). `Chat/Runtime` holds `ChatSessionRuntimeFactory`, which builds the session runner (`makeSessionRunner(toolAuthorizationHandler:featureRuntime:mcpRuntime:backendFactory:sessionToolHost:)`): the backend is chosen in one place of the runtime, `ChatSessionRuntimeFactory.productionBackendFactory`; `zen` and a host app are composition roots that inject it; no other layer of `ZenCODERuntime` or `ZenCODECore` chooses a backend. `Chat/Host` holds the session host, the container of the chat sessions of one process (see *The session host* under the Compatibility Contract): `ChatSessionHost`, the slots a channel opens (`ChatSlotDescriptor`, `ChatSlotIdentity`, `ChatSlotInteraction`, `ChatSlotID`), the incarnations they run (`ChatSessionIncarnation`, with their epochs), the prompt reservation (`ChatPromptReservation`, `ChatSessionOperationState`), the shell snapshot of the host (`ChatShellSnapshot`, `ChatShellTelegramState`, `ChatSessionHost+Shell.swift`), the Telegram router and dispatcher shared per host, and the sleep assertion; the task graphs stay with the runner's orchestrator. `Chat/State` holds the observable session state: `ChatSessionStateReducer`, a presenter that builds a `ChatSessionSnapshot` from one ordered log per session, and `ChatPendingRequestHost`, a host that publishes the operator interactions in that snapshot until the client resolves them (see the transient rule above), and that implements `pickAttachments(startingAt:)` by publishing `ChatPendingRequest.Kind.pickAttachments(startingAt:)`, resolved with `Answer.attachments(_:)`. The public API of the layer follows the semver rule of the Compatibility Contract; `ChatCommandFence`, `ChatPlanningCommandPolicy`, `ChatSessionStateStore`, and `ChatCommandState` are internal. Channels keep their transport, the rendering of the overviews, their own commands (the terminal's `/telegram`, `/voice`, `/feature`, `/cron`, `/exit`, and `/tools logs`, and ACP's `/telegram`), the handover of their slot to Telegram and back, voice, and the steps only they have (the terminal's status bar). |
| `Sources/ZenCODECore/TUI` | Terminal-only state, input, rendering, and presentation. `TerminalChatRenderCoordinator` is the sole actor owner of stateful chat writes and streaming formatter/cursor state; the coordinator declaration itself keeps only actor state, initializers, and cursor topology, while cohesive implementation units live in same-domain extension files (streaming and write coalescing, transcript messages, tool-block lifecycle and row ownership, overview arbitration, diagnostics/snapshot barriers, and low-level channel output). Its actor-confined overview arbitration, tool-block accounting, and per-channel/pending-write value state live in `TerminalChatRenderState` value types, while stateless text normalization lives in `TerminalChatTextFormatting`, `TerminalTranscriptRendering` and `TerminalTranscriptTextBlock` (`Chat/Presentation`) are the one rendering of the blocks of a transcript (the prompt band and the rule between turns, the `💬` mark and the Markdown of a response, the title, Markdown, and style of a reasoning block), shared by the coordinator, live and when it replays a restored session, and by the `/subagent` detail, which differ only in their `TerminalTranscriptSurface` (the scrollback or a panel of a given width; tool calls share `TerminalChat.toolPresentationRows`; on both surfaces the control, bidirectional and join characters of the model's text become spaces before Markdown and again in what the parser decodes from entities (`TerminalTranscriptRendering.panelSafeText`), so only the renderer's own sequences reach the terminal, and only `http`/`https` links become hyperlinks), `TerminalMarkdownStreamFormatter` owns incremental Markdown state, and `TerminalWidth` centralizes cached terminal-width probes, on which `TerminalTextMetrics` builds the text and geometry measures (display width, physical rows, terminal columns); both live in `ZenCODERuntime` (`Presentation/Terminal`). Several pure helpers have moved out of the extensions of `TerminalChat` into namespace enums: `ToolArgumentReader`, `ToolLanguageHint` (with the public `TerminalChat.codeLanguageHint(forPath:)` as forwarder), `ToolMutationClassifier` and `ToolSnippetRenderer` for the source rows of a tool call (`Chat/Presentation`), `TerminalSubAgentOverviewLayout` for the sub-agent overview, and `TerminalTaskGraphLayout` for the task-graph Markdown. The Telegram channel reads four functions of these enums (`TerminalSubAgentOverviewLayout.statusRows`, `partialResponses`, and `markdownResponses`, and `TerminalTaskGraphLayout.markdown`), so they live in `ZenCODERuntime`, under `Presentation/Terminal`, with the terminal-text primitives they build on (`TerminalANSIText`, `TerminalStyle`, `TerminalMarkdownPalette`, `TerminalWidth`, and `TerminalTextMetrics`): the declaration of `TerminalSubAgentOverviewLayout` with its inline rows, its activity line at the inline density, and its responses, whose types (`TerminalSubAgentPartialResponse` and `TerminalSubAgentMarkdownResponse`) the coordinator names `TerminalChatRenderCoordinator.SubAgentPartialResponse` and `SubAgentMarkdownResponse`. `TUI/Chat/Tools` extends the layout with the rest of the section (densities, row budget, elision, physical rows, the canonical tool rows, and the rendered thinking paragraph; `TerminalChat` keeps publication and refresh). They produce terminal-styled rows (ANSI, indentation); the ANSI is stripped downstream: the channel strips the task graph and the response headings with `TerminalANSIText` (`TelegramChannelPresenter+Overviews.swift`), and the Telegram runtime strips the status rows (`TerminalTelegramTurnActivity.singleLine`, in `Telegram/Presentation/TerminalTelegramTurnActivity.swift`). `TerminalStatusBar` separately owns status and input-panel rendering state. `TerminalChat` is one slot of a `ChatSessionHost` (`ChatSlotIdentity.terminal`, `keepsSelectionOnNewSession: true`, and `publishesState` and `mirrorsRequests` only with `--session-link`; `TUI/Chat/SessionLink` then serves the calls of the linked `zen`, while without it `TUI/Chat/SessionTools` hosts the `sessions.*` tools of the interactive chat and `TUI/SessionTabs` opens their tabs, see [Session Tools](#session-tools)), opened in its `init` with its first session, and runs the controller of the slot's current incarnation (`chatSession`); it follows the slot through the host's incarnation observer when `/sessions new` or `/sessions load` replace the session, while the slot's Telegram channel follows the new controller by itself and its own per-session steps keep running in the channel hooks; the host is given by `ZenCODECommandLineRunner` or built over the runner the chat receives or creates, and ends the chat's session with `closeSession(in:)`. Shared runtime types must not be introduced here. Telegram runtime lives under `Telegram` and the channel of a slot under `Chat/Channels/Telegram`; in `TUI/Chat/Telegram`, `TerminalChat+Telegram.swift` holds the `/telegram` command, the notice sink, the status line, the dormant admission, the catch-up rendering, and the adoption of a turn still running from Telegram. |
| `Sources/zen` | The executable composition root, the call that makes `zen` the helper of its sandboxed commands (see [Command Sandbox](#command-sandbox)), command-line dispatch (`--setup` among the options, which runs the interactive setup and exits), the startup configuration gate that stops every mode except ACP when the configuration is missing or invalid, optional-feature installer CLI, and, on macOS only, the `--ui` launcher of the macOS app: `ZenCODEMain` validates the forwarded options with `ZenAppLaunchCommand` (runtime, `Support/App`), stops with the not-configured message when ZenCODE is not configured, and lets `ZenAppLaunchCommand.run` build, install, and open the app, so that the terminal returns at once. The backend is chosen in one place of the runtime, `ChatSessionRuntimeFactory.productionBackendFactory`; `zen` and a host app are composition roots that inject it; no other layer of `ZenCODERuntime` or `ZenCODECore` chooses a backend. `ZenCODEMain` passes it to `ZenCODECommandLineRunner.main(arguments:backendFactory:)`. `ZenCODEMain` handles `zen --setup` itself, through `ZenCODESetupCommand.run()` (Core, `Setup/ZenCODESetupCommand.swift`), before it reaches the command-line runner; no setup handler exists, and a chat never rebuilds its configuration or its TUI around a setup. |
| `Tests` | Root-package unit targets: `ToolCoreTests`, `FeatureKitTests`, `FeatureMCPBridgeKitTests`, `LocalToolsSupportTests`, and `ZenCODECoreTests`, which depends on both `ZenCODECore` and `ZenCODERuntime` and adds `@testable import ZenCODERuntime` where a file uses runtime internals. `ZenCODECoreTests` keeps only the core suites: the memory engine and its persistence (`Memory/Engine`) and the journal timestamps (`Memory`), the memory facade, persisted-format and session-store contracts (`Storage`), ACP compatibility and wire formats (`ACP`), the task-graph orchestrator, sub-agents and provider accounts (`Runtime`), provider streams (`Remote`), permissions and file boundaries (`Tools`), file undo (`FileChanges`), invalid manifests and cleanup (`Setup`), bundled-feature catalog parity and feature consent (`Features`), and the public Chat API and consent (`Chat`). `Sources/Features/ConfluenceTools` and `Sources/Features/MacosTools` have package-local tests; `Sources/ZenApp` and the remaining features have no test target. |

The former public `ZenCODESetup` module is intentionally folded into
`ZenCODECore`; repository consumers import `ZenCODECore` for setup APIs.

### Responsibility-based subtrees

Internal directories group cohesive responsibilities within the two targets
without changing public names, feature paths, wire formats, or persistence:

```text
Sources/ZenCODERuntime/
├── Agent/
│   └── Core/
│       ├── Commands/         # Parsing, transient state, plans, and workflow control
│       │   └── Prompts/      # Planning/workflow prompt text, unchanged by relocation
│       └── Coordinator/SessionRunner/  # AgentCoreSessionRunner and its domain companions
├── Features/                 # Optional-feature catalog, management, runtime, and scaffold
│   └── Catalog/ Management/ Runtime/ Scaffold/
├── Models/                   # Public DTOs such as MemoryEntry, plus Thinking/
├── Presentation/             # Styling-free presentation policy shared by every channel
│   └── Terminal/             # Terminal-text primitives, task-graph and sub-agent overview layouts
├── Remote/
│   └── Realtime/             # Live provider client: model registry, dialects, connection, and the voice attachment
├── Runtime/                  # Configuration/, IO/, Sessions/ (Launcher/ is in ZenCODECore)
├── Support/                  # Cross-cutting helpers split by concern
│   └── App/ Compatibility/ Diagnostics/ Prompting/ Process/ Scheduling/ Secrets/ Storage/
├── Telegram/
│   ├── Transport/            # Bot API, multipart encoding, and rate governance
│   ├── Routing/              # Dispatcher, mailbox, leases, routes, and update offsets
│   ├── Control/              # Control service, commands, and permission requests
│   ├── Attachments/          # Inbound files, artifact policy, and consent
│   ├── Pairing/              # Pairing service and grants
│   └── Presentation/         # Rich messages, streaming, shared chat, and progress
└── Voice/
    ├── LiveCall/             # `/live`: the GPT-Live call, its requests and session observer, signaling, control channel, and feature media
    ├── Mode/                 # VoiceModeSession (`/voice` and `/live`), host contract, the live voice controller, and its macOS audio device
    └── Realtime/             # Live voice link, PCM16, and the macOS and Linux audio devices

Sources/ZenCODECore/
├── ZenCODERuntimeReexport.swift  # @_exported import ZenCODERuntime
├── ACP/                      # JSON-RPC adapter: routing, lifecycle, permissions, updates
├── ChannelCommands/          # Terminal commands a host app runs on the controller's interaction host
├── Runtime/Launcher/         # CLI composition: launcher, headless and Telegram runners
├── TUI/                      # Terminal-only state, input, rendering, and presentation
│   ├── Chat/Presentation/RenderCoordinator/
│   ├── Input/                # LineReader/, CheckboxMenu/
│   ├── Permissions/          # Terminal consent adapter and workspace trust prompt
│   └── Rendering/            # Markdown/, CodeBlocks/, StatusBar/
└── Setup/
    ├── Profiles/             # Agent instructions, bindings, and tool/skill selection
    ├── Models/               # Providers, catalogs, and model selection
    ├── Interaction/          # Menus, prompts, and response language
    ├── Integrations/         # Features, memory embeddings, and Telegram setup with the Linux voice-message files
    └── Maintenance/          # Data management and configuration reset

Tests/ZenCODECoreTests/
├── ACP/                       # ACP compatibility and wire-format suites
├── Chat/                      # Public Chat API and consent suites
├── Features/                  # Bundled-feature catalog parity and feature consent suites
├── FileChanges/               # File undo suites
├── Fixtures/                  # Recorded ACP v1 wire and a scripted feature
├── Memory/                    # Memory engine (Engine/) and journal timestamp suites
├── Remote/                    # Provider stream suites
├── Runtime/                   # Task-graph orchestrator, sub-agent, and provider account suites
├── Setup/                     # Invalid manifest and cleanup suites
├── Storage/                   # Persisted-format, memory facade, and session-store suites
├── Support/                   # Shared test helpers
└── Tools/                     # Permission and file boundary suites
```

Other top-level areas under `Sources/ZenCODERuntime/` (not expanded above) are
`Chat`, `Context`, `FileChanges`, `Memory`, `Skills`, `Statistics`, and
`Tools`; `Remote` and `Voice` show only the subtrees of the
live models, and keep their other files and directories at their root.

`Setup` retains its runner, requirement, and shared setup types at the root.
Command files extend the existing `PlanningCommandKernel`; they do not create a
second coordinator or task-graph owner.

## Core and Optional Features

The core (`Sources/ZenCODERuntime`, `ZenCODECore`, `ToolCore`, `FeatureKit`,
`FeatureMCPBridgeKit`, `LocalToolsSupport`, `zen`, and the root
`Package.swift`) knows generic contracts only. No optional feature is named in
it: no ID or product, no tool name or namespace, no source path, and no text or
rule written for one feature, in code, comments, or model-facing text. Nothing
in it imports, depends on, or links into `Sources/Features`. The only place of
the root package with feature names is the generated catalog in
`Sources/ZenPackageMetadata`. `CoreFeatureSeparationTests` reads from that
catalog the IDs (earlier ones included), product names, source folders, tool
aliases, and tool namespaces, and fails on a core source that uses one of them:
IDs, products, folders, and aliases anywhere, tool namespaces in comments and
string literals, and a one-word ID only where it is written as an ID. It does
not find a feature described in prose, such as by its title or by what it does.
It also checks that nothing in the core imports, depends on, or links into a
feature package. Xcode as an ACP client, GitHub as a
source of skills, the `git` executable the core runs, and the retired
`search-tools` package folded into the core are not optional features.

A feature says what it needs in three places.

**Per tool, `hostContract`** (`ToolHostContract` in `ToolCore`). It is declared
by `FeatureTool.hostContract`, `MCPFeatureConfiguration.hostContract(for:)`, or a
manifest tool, and carried by `--list-tools` and the descriptors. Every field is
optional, and an absent contract means that nothing is known; one that is not an
object counts as `requiresPreflight`, because the tool declared something this
host cannot read:

- `requiresPreflight`: the host asks the feature before every call.
- `effect`: `observation` (the call only reads the workspace) or `verification`
  (a build or test whose outcome is evidence). Absent: the call may change the
  workspace. [Memory learning](memory.md) relies on it.
- `fileAccess`: which calls edit project files (`editsFilesWhen`) and which
  arguments name files (`locations`, as paths or Git pathspecs with an optional
  base directory). The `locations` of the ACP row of a call come from it, and
  so does whether its `kind` is one of a file change; a call
  without a contract takes the `toolFileAccess` of the catalog, for
  presentation only.
- `liveFrames`: the tool is a source of live frames for the model. It takes an
  `action` of `start`, `status`, or `stop`, answers `streaming`, emits
  `screen.frame` and `screen.ended`, and supplies its own words for the model
  (`guidance`, `staleFrameHint`, `unsupportedModelHint`).

A call carries its contract as runtime metadata, never in the saved history.

**Per call, the preflight and the verification** (`FeatureKit`). For a tool that
declares `requiresPreflight`, the host runs `--preflight <tool>` (or the
`preflight` operation of `--serve`) with the arguments of the call.
`FeatureTool.preflight` has no effects and answers the authorization the call
needs (an operation to show the user, or a shell command that follows the
`local.exec` policy) and how it depends on live frames. A preflight that fails,
times out, or cannot be decoded stops the call. An output that conforms to
`FeatureInvocationVerificationProviding` adds `verification` to the invocation
envelope (what was verified, whether it succeeded, and a summary); it is
advisory, ignored when it cannot be decoded, and never persisted.
A `FeatureSpecTool` whose spec is `mutating` declares `requiresPreflight` by
default, and its preflight asks the user to approve the call: the tool name and
its arguments as JSON with sorted keys, without `confirm`, which the model sets
itself. `github.api` and `gitlab.api` declare their own, to ask for every method
but GET. `debug.start` (`mode=attach`, `adapter=custom`, passthrough keys that
run another executable) and the `macos.<app>` actions that delete or send ask in
the same way, only for the calls that also need `confirm=true`: the feature still
refuses those without it, but the barrier is the host's request.

**Per feature, the `host` block** of `feature-distribution.json`, copied into
the catalog (`SwiftFeatureHostDeclaration`):

| Key | What it declares |
| --- | --- |
| `selectionAliases` | Further names that select the feature in `/tools`. |
| `legacyIDs` | Earlier IDs, still accepted in saved selections as `<id>` and `feature:<id>`. |
| `consentRequiredTools` | Tools that need consent at every call when they declare no preflight. |
| `liveFrameTools` | Tools that share live frames, so that an installed feature without their contract is reported as outdated. |
| `services` | Calls the host makes on its own, such as `mail.send` for scheduled prompts or `live.call` for the media of a `/live` call. Catalog only. A feature with a service and no tool is not listed in `/tools`. |
| `profiles` | Default tools and instructions of the recommended agent profiles. Catalog only. |
| `applicationUsageDescriptions` | `Info.plist` descriptions of the permissions requested through the app. Catalog only. |
| `supportDirectories` | Directories in the support directory, with ASCII names: backup exclusions, process lock, and cleanup groups. Catalog only. |
| `toolFileAccess` | By tool name, the `fileAccess` of the tool's contract, used to present a call without a contract. Never used for consent or memory. Catalog only. |

`SwiftBundledFeatureCatalog.host(forFeatureID:manifestHost:)` is the one rule that
combines them: an installed `feature.json` may declare a block, which then
replaces the catalog's except for the catalog-only keys; without one, the
catalog's applies, so a feature installed earlier already has it. The names that
need consent are the union of both: a manifest can add one of its own feature's
tools, never remove one of the catalog.

**Consent is fail-closed.** The gate
(`DirectToolExecutor+ConsentGate.swift`) decides in this order. A local
tool that changes files asks when a path is outside the workspace; the paths come
from `LocalFileMutation`, which the tool itself uses to run. A tool of a feature that declares
a preflight asks what the preflight says. A name in any `consentRequiredTools`
(whoever serves it: a feature, an MCP server, or a provider), or a tool that the
host cannot match to the tool list of its feature, gets a generic request with
all the arguments, whatever their length, at every call. The gate waits for a
tool list at most the invocation timeout of the feature (60 seconds without one);
after that the list could not be read, like one that failed, and the request says
so. Only a tool of a catalog feature that listed its tools and declares no
contract gets the advice to run `zen --setup`. What the gate read holds for one
revision of the catalog: after a reload neither the preflight nor the call runs.
A request exists only because the gate found it necessary, so no authorizer
approves one by its tool name. Full access skips the prompt, not the preflight.

**Catalog.** `feature-distribution.json` of each package is the source. The two
files in `Sources/ZenPackageMetadata` are generated from them by
`ZenFeatureCatalogRenderer`, which `feature.promote` uses too, and
`SwiftBundledFeatureCatalog` decodes the records they carry
(`declarationJSON`), so no other file lists features. A promotion does not
publish the catalog-only keys of a `feature.json`: they keep the value the
catalog already has, and the report names them.

**Features installed before these contracts** keep working, with the
conservative defaults until they are updated (`zen --setup`): every call of
`git.push`, `git.restore`, `macos.run`, or `desktop.run` shows the generic
request; a `start` of `macos.screen` asks to update the feature, unless the model
cannot receive the screen anyway; and memory
learns nothing from a turn that uses a tool of `swift-tools` or `git-tools`.
The ACP rows of their file changes stay file changes, through the catalog's
`toolFileAccess`. Scheduled-prompt mail keeps working,
because the service comes from the catalog. All new fields are optional, so a
new feature also remains usable with an older host.
`git-tools` now only reads, but its catalog record keeps `consentRequiredTools`
(`git.push`, `git.restore`) and the `toolFileAccess` of `git.restore` for the
copies installed earlier and the saved sessions that replay their calls.

## Dependency Direction

Arrows point from a dependency to its consumer. The actual direction is from
reusable leaf/support modules toward the runtime and executable composition
root:

```text
ToolCore ──→ FeatureKit ──→ LocalToolsSupport
    └────────────────────→ FeatureMCPBridgeKit
FeatureKit ──────────────→ FeatureMCPBridgeKit

ToolCore / FeatureKit / FeatureMCPBridgeKit / LocalToolsSupport
ZenPackageMetadata ─────→ ZenCODERuntime ──→ ZenCODECore (re-exports ZenCODERuntime)
ToolCore / FeatureMCPBridgeKit / ZenPackageMetadata ──→ ZenCODECore

ZenCODECore / ZenPackageMetadata ───────────────────────────────→ zen

ZenCODE root products ──→ Sources/Features/<Feature>/Package.swift
                              ├───────────────────────────────→ package-local implementation
                              └───────────────────────────────→ feature executable
```

`FeatureMCPBridgeKit` depends on `FeatureKit` and `ToolCore`;
`BrowserToolsFeature` depends on `FeatureKit` and is composed only by its thin
package-local `browser-tools-feature` executable; the package-local
`XcodeToolsFeature` implementation depends on the generic MCP support products
and is composed only by its package-local `xcode-tools-feature` executable;
`LocalToolsSupport` depends on `FeatureKit`; `ZenCODERuntime` contains the
internal `Memory/Engine` source area and consumes all generic support targets
plus `ZenPackageMetadata`. `zen` depends on `ZenCODECore` and
`ZenPackageMetadata`. `ZenCODECore` depends on `ZenCODERuntime`, which it
re-exports, and on `ToolCore`, `FeatureMCPBridgeKit`, `ZenPackageMetadata`, and
swift-markdown, the modules its own files import; it contains the interactive
setup implementation, `TUI`, ACP, and `Runtime/Launcher`. `ZenCODERuntime`
never depends on `ZenCODECore`, and the module boundary makes the compiler
enforce it: no runtime file can reach `TUI`, `Setup`, ACP, or
`Runtime/Launcher`. The runtime symbols those areas use are `package`, so the
public surface is the one integrators see.
`TUI` and ACP may consume neutral runtime
contracts, but Agent, Remote, and ACP code must not depend on terminal
presentation types; the terminal-text primitives under
`Presentation/Terminal` are runtime presentation helpers, which the Telegram
channel shares with the terminal. `Chat` depends only on the Agent, Tools,
FileChanges, Features, Memory, Skills, Support, Presentation, and Runtime
domains, on the live voice link of `Voice/Realtime` (that type and its events
alone), on `LiveCallScreen` of `Voice/LiveCall` (that type alone, which
`ChatSessionManagementRuntime.sharedScreen(sessionID:)` returns; never
`Voice/Mode`), and its Telegram channel (`Chat/Channels/Telegram`)
on the `Telegram` runtime; it never depends on `TUI` or ACP. The live voice
client of `Remote/Realtime` depends on the same link and on no controller, audio
device, or `Chat` type, and `Voice/Mode` and `Voice/LiveCall` depend on `Chat`,
not the reverse (see *Live voice* under the Compatibility Contract). `TUI`, ACP, and
`Runtime/Launcher` depend on `Chat`, never the reverse, and the TUI and ACP
drive Telegram through the host: they hand their slot to its Telegram channel
and back, and neither runs the link itself. The host (`Chat/Host`) depends on
the controller, the reducer, the Telegram channel and its runtime objects, and
the runner, never on a channel of its own;
`TUI`, ACP, and `Runtime/Launcher` open their slots in it. Remote providers receive backend factories through runtime
contracts rather than constructing Agent coordinators directly. The backend
is chosen in one place of the runtime,
`ChatSessionRuntimeFactory.productionBackendFactory`; `zen` and a host app are
composition roots that inject it; no other layer of `ZenCODERuntime` or
`ZenCODECore` chooses a backend.

## Memory Ownership and Persistence

Durable memory storage, retrieval, embedding, recall, and the persisted graph
format are part of this contract and are specified in
[memory.md](memory.md). `ZenCODERuntime` owns the `MemoryEngine` and its public
`MemoryService` facade, re-exported by `ZenCODECore`; the per-workspace graph files under the support directory are the
authoritative stores, and every session, whatever the role of its profile, uses
the one of its working directory. Their format changes only through an
explicit migration. Every `memory.*` tool refuses a `project` argument
(`MemoryTool.ProjectArgumentError`), before anything is read or written.

`/memory verify`, `/memory verify page <n>` and `/memory verify <id>` are a read-only check owned by
`ZenCODERuntime`, in `Sources/ZenCODERuntime/Memory/MemoryVerification.swift`.
They run on the workspace graph of the caller's profile, through the same
read-only snapshot that `memory.read` takes (`MemoryService.verifyEntries` for
summary and pages, `verifyEntry` for one id). They read file metadata of the
cited paths only, follow no symbolic link, write nothing, and are not
`memory.*` tools. Their behavior and limits are
in [memory.md](memory.md#verifying-project-memory-with-memory-verify).

**Announced migration: memory graph version 4.** A graph is now two files:
`memory.graph.json`, whose entries no longer carry `embedding`, and the binary
`memory.graph.json.vectors` next to it. Versions 1–3 still load and are
rewritten as version 4 only by the first save; earlier builds reject a
version 4 graph with `unsupportedGraphVersion(4)` and leave both files
untouched, and there is no export back to version 3. The cleanup backup is the
pair `memory.graph.json.bak` and `memory.graph.json.vectors.bak`. The layout,
the fingerprint and the coherence guarantees are specified in
[memory.md](memory.md).

**Announced removal: local embeddings.** Versions 10.1.0 and 10.2.0 offered
**Use local embeddings** in `zen --setup` › Memory embeddings: the build of
`llama-server` from a pinned llama.cpp commit, the download of the GGUF models,
a server shared by every `zen` and ZenApp process, the lease of its clients, and
the setup choice. All of it is removed, and ZenCODE no longer builds, starts, or
stops such a server. BM25, the manual endpoint, the OpenRouter preset, and
`ZENCODE_MEMORY_EMBEDDING_ENDPOINT` are unchanged, so the vectors come from an
endpoint only; whoever wants them computed on the same machine runs an
OpenAI-compatible server of their own and configures it as an endpoint. The
manifest version stays 15 and the graph format is unchanged. The key
`memoryEmbedding.local` is no longer read: a value with only `local` decodes as
disabled (BM25 only, with no fallback to the environment variable), as in the
releases that predate 10.1.0, and the key leaves the file at the next save; a
value with `endpoint` and `local` together keeps the endpoint.
`AgentMemoryEmbeddingLocalSettingsManifest`,
`AgentMemoryEmbeddingSettingsManifest.local`, `init(local:)`, `isLocal` and
`localModelID` leave the public API of `ZenCODERuntime`, which is a breaking
change. The vectors that a local model computed stay in the graph files and are
never compared with those of another provider, so those entries are found by
keywords until Data management › **Rebuild memory embeddings** embeds them again
with a configured endpoint; Clean memory › **Graph hygiene** removes them, and
no longer keeps the vectors of a local provider that is not available. The
memory tools no longer wait for a server to start. `<support>/embeddings/` is
neither read, written, nor deleted, and `SupportDirectoryArchive` still leaves
it out of an export; the user deletes it by hand. A `llama-server` that is still
running is not stopped by ZenCODE, and neither Reset configuration nor Import
backup stops any server. The operator note is in
[memory.md](memory.md#local-embeddings).

## Usage Statistics Ownership and Persistence

`ZenCODERuntime` owns the optional usage statistics
(`Sources/ZenCODERuntime/Statistics`): `UsageStatisticsRecorder` accumulates
them in memory, `UsageStatisticsStore` persists and reads them, and
`UsageStatisticsReport` builds what `/stats` shows
(`ChatSessionController+StatsCommand.swift`, the only reader);
`BindingStatistics` builds `/stats bindings`.

**Accumulation.** Each request whose stream completes calls
`UsageStatisticsRecorder.current.record(...)` once, from the generation clients,
so a round retried or cancelled afterwards still counts. `record` updates a
lock-guarded dictionary keyed by day, provider id, and trimmed model id (no I/O),
and `recordVerdict` queues a binding verdict under the same lock.

**Flush points.** `scheduleFlush()` hands the pending deltas and verdicts to one
detached utility task and never waits: it runs from a `defer` at the end of
`AgentCoreBackend.sendPrompt` and of each delegated turn in
`DirectSubAgentRuntime+WorkLoop.swift`, whose backends skip `sendPrompt`.
`flush()`, which waits for the writes in progress, runs in
`AgentCoreSessionRunner.shutdown(keepingExternalTools:)`, in `/stats`, and in
`/stats bindings`. A failed append goes to `ZenLogger`; only the deltas that
reached no file are put back, so a retry cannot count anything twice, and verdicts
never are.

**Persistence.** `<support>/usage/usage-YYYY-MM.jsonl`, by the day and month of
`UsageStatisticsRecorder.dayCalendar`. Every line is a delta, not a total, or a
binding verdict, versioned `"v":1` (fields in [zen.md](zen.md#usage-statistics)).
The files are append-only and multiprocess: a flush is one `O_APPEND` `write`
(mode `0600`) per month file for the deltas and one for the verdicts, with no
lock and no read-modify-write cycle, begun with a newline so a line cut short by
a crash is not fused with the next. `load(days:)` sums the lines of each key at
read time and skips damaged ones; only **Clean usage statistics** deletes whole
months.

**Binding verdicts.** The coordinator judges a sub-agent as it closes it:
`agent.close` takes the optional `accepted` and `complexity`, and
`DirectSubAgentRuntime.closeAgent(arguments:rootSessionID:)` is the only place
that records a verdict, after the close succeeded, for an agent on a model binding
(`configuredModelID`) with a completed turn, with or without a task, and only
while the collection is on. An agent takes one verdict (`AgentRecord.hasVerdict`,
read on the live record). Its complexity is that of the claimed task
(`TaskClaimReceipt.complexity`); the `complexity` argument counts only for an
agent without a task. An agent already closed only takes the verdict: its close
does not run again. A call with `accepted` answers without the agent's output,
which `agent.wait` has already delivered. The two arguments, the sentence of the
`agent.close` description that asks for them, and
`TaskRecord.bindingVerdictPolicy`, added by
`SystemPromptBuilder.collaborationSection`, exist only while the collection is
on: turning it on adds that instruction to the coordinator's prompt. The line
shares the month file and the `"v":1` of the deltas; the delta reader skips it,
as it lacks their fields. `loadVerdicts()` picks verdict lines by their first
sorted key, `accepted`, and ignores those with another `v`, an invalid `day`, or
a `complexity` out of range. The write runs in the background flush: a failed one
is logged and never reaches the `agent.close`. A verdict names the canonical
model ID: `BindingStatistics.markdown` resolves each binding to it through
`AgentDelegationCatalog` (falling back to its `modelID`) and never matches by the
binding `id`, which outlives a change of model.

**Process settings.** `AgentRuntimeSettingsApplication` (`Agent/Settings/Store`)
is the one place that applies the saved settings that govern process-wide state:
`diagnosticLogLevel` to `ZenLogger` and `usageStatisticsEnabled` to
`UsageStatisticsRecorder.shared`. Only `ZenCODECommandLineRunner.main` and
`ZenAppRuntime.readLaunchConfiguration` call it, once per process; launchers and
session factories do not, and the manifests a host hands to the runtime are never
applied (see [embedding.md](embedding.md#process-settings)). Both keys are
additive and optional (tolerant decoding, manifest version still 15): earlier
versions ignore them but drop them when they rewrite `settings.json`.

## Tool Call History Ownership

`ZenCODERuntime` keeps the recent tool calls of each session in memory only
(`Sources/ZenCODERuntime/Tools/ToolCallHistory.swift`), for the terminal's
`/tools logs`, the only reader. Tool calls are not written to the system log:
`SystemLogEmitter` carries only the opt-in diagnostics of `ZenLogger`.

**Recording.** At the end of every call, a `DirectToolExecutor` that holds a
`ToolCallHistory` (`toolCallHistory`, optional, internal) adds one redacted and
bounded `ToolCallHistoryEntry` to it. An executor without one records nothing
and never creates one. Recording takes a short `Mutex` and nothing else: no
process and no I/O. The owner of an entry is the executor's
`sharedChatRootSessionID` when it is not blank and differs from the session
that ran the call (a delegated agent, also a closed one), otherwise that
session; a call without a non-blank session ID is not kept. Each session keeps
its latest 100 calls, and the history keeps the 32 sessions written most
recently. Every limit of an entry counts characters, not bytes (arguments 4,096,
error description 8,192, summary 2,048, identity fields 512, model 1,024,
working directory 4,096), and the underlying errors of a thrown error are kept
four levels deep and four wide at most.

**Ownership.** Only the interactive terminal's runner owns a history, because
only the terminal reads it: `ChatSessionRuntimeFactory.makeTerminalSessionRunner`
(`package`) builds that runner, and `TerminalChat` (for the runner it creates
when it is given none) and `ZenCODECommandLineRunner` (its `.tui` mode) use it.
Every other runner records nothing: the public
`ChatSessionRuntimeFactory.makeSessionRunner` and `AgentCoreSessionRunner.init`
(embedders, the macOS app), the headless runner, the Telegram runner, and the
ACP bridge. For them `toolCallHistoryStore` is `nil`, no executor holds a
history, and `toolCallHistory(sessionID:)` returns `[]`. A sibling runner
(`makeSiblingRunner()`) of a recording runner records in a history of its own;
that of a runner that does not record does not record either. The history lasts
as long as the runner, so it survives the backend rebuilt for a model, agent, or
working-directory change.

**Propagation.** There is one path, the configuration: the runner puts its
history in the `AgentRuntimeConfiguration` of every backend it builds
(`toolCallHistory`, internal; `renormalized` keeps it through every change), and
the backend clients give it to their `DirectToolExecutor`. The configuration of
every delegated agent descends from its parent's: the factory of the sub-agent
backends starts from the configuration of the parent backend and
`applyingSubAgentBackendContext` keeps it, so the executors of all delegated
agents record in the root's history without `DirectSubAgentRuntime` or
`BackendContext` carrying it.

**Reading.** The terminal reads the calls of the session it shows with
`AgentCoreSessionRunner.toolCallHistory(sessionID:)` (`package`, nonisolated),
which needs no backend and starts no discovery. The history is never part of a
snapshot, a checkpoint, the ACP wire, or the public API.

## Session Tools

The `sessions.*` tools (`SessionTool`, in `Sources/ZenCODERuntime/Tools/Sessions`)
let a session work on the other sessions of a host: list, open, prompt, message,
inspect, read, answer, stop, and show them. None of them deletes a session, and
only `sessions.send` can close one, with `/exit` (**Closing** below). Otherwise
the user closes them, by hand or when asked as the session that opened them ends
(**Closing** below, in the terminal and in the app). The runtime declares and
dispatches them, and the host of the sessions runs them. The sessions of the
macOS app and the interactive terminal chat are such hosts (see **App host** and
**Terminal host** below). An embedder offers the tools as described in
[Session Tools](embedding.md#session-tools).

**Host.** Only a runner built with a `SessionToolHost` has them
(`ChatSessionRuntimeFactory.makeSessionRunner(…sessionToolHost:)`, `nil` by
default). Its closure gets each `SessionToolCall` and returns what the model
reads. Its `surface` words the descriptors. Its `instructions`, if any, are a
section of the system prompt, after the working-directory and worktree
sections, of a session that may call one of the tools
(`ChatSessionController.sessionToolsSection`). The host travels in
`AgentRuntimeConfiguration.sessionToolHost` to the `DirectToolExecutor` of
every backend the runner builds. A slot can bring its own
(`ChatSlotDescriptor.sessionToolHost`): `ChatSessionHost` then runs it on a
dedicated runner built with it (`makeSiblingRunner(sessionToolHost:)`), so each
call reaches the host of the session that made it. Without one, a slot keeps the
host of `ChatSessionHost.runner`, on that runner or on a sibling of it.
`ChatSessionController.offersSessionTools` says whether the model of a session
can call the tools now.

**Offer.** The descriptors of the host come before those of tool providers, MCP
servers, and features, so none of them takes these names. They are not in
`DirectToolCatalog.baseDescriptors` or `coreDescriptors`, so a `readOnly`
profile that selects them keeps them. Their tool group is `sessions`
(`TerminalToolSelectionCatalog.sessionsKey`), which exists only where there is a
host (`ChatSessionManagementRuntime.sessionToolDescriptors`). The profile editor
of setup lists it too, with the descriptors of a terminal host
(`SessionToolHost.descriptors(for:)`), so that saving a profile keeps
`sessions`. Without a host, a profile that names the group (`sessions` or
`session`) is granted nothing by that name.

**Run.** The `sessionTool` step of the dispatch chain (`DirectToolDispatchStep`)
serves a call before the consent gate: these tools ask no consent, with one
exception. Under a read-only grant (`ReadOnlyToolGrant`), a tool that gives
another session text or work (`SessionTool.sendsToAnotherSession`:
`sessions.open`, `sessions.send`, `sessions.message`, and `sessions.answer`)
first asks the user (`requireSessionToolConsent`), since that session may do
what this one may not. The request is the generic one of the gate, whose command
is the name of the tool and its arguments, and it is decided as any request is,
by a saved "Always" or `.fullAccess` too. The host is not called unless it is
approved: unlike the gate, an executor without an authorization handler refuses
the call.

**Delegated agents.** A delegated executor
(`DirectToolExecutor.isDelegatedExecutor`) neither offers nor runs them,
whatever its grant.

**Questions of the user.** A plain prompt of a guiding session answers a Goal or
Planner question that the guided session waits for
(`ChatSessionController.awaitsReply()`) only when the last turn there was of the
guiding session (`SessionToolNews.isTurnOfController`). Otherwise the line does
not run and is not taken as the reply: the guided session says so, and the guide
is told with a `lineEnded` event (`SessionToolReply.waitsForUserReplyText`).
Slash commands run as usual.

**Shared logic.** `Sources/ZenCODERuntime/Chat/SessionTools` holds what every
host shares:

- `SessionToolAnswer`: what `sessions.answer` can give a waiting request. It
  never gives a tool consent, access to a folder, or an attachment: keep it so,
  as only the user gives those. What the user decides in a Telegram chat is a
  `SessionToolUserAnswer`, another type (**Telegram** below).
- `SessionToolUserRequest` and `SessionToolUserAnswer`: a request that only the
  user can decide, as another session needs it to ask it in their Telegram
  chat, and what they decided there.
- `SessionToolText` and `SessionToolFacts`: the text of `sessions.status` and
  `sessions.read`.
- `SessionToolPrompt`: what `sessions.send` and `sessions.open` may send, which
  is text and a few slash commands, never one that removes plans.
  `line(for:acceptsExit:)` also takes `/exit`, without arguments, which both
  hosts ask for in `sessions.send` alone.
- `SessionToolReply`, with `SessionToolSubmission` and `SessionToolStop`: the
  line of `sessions.list`, and what `sessions.send`, `sessions.message`,
  `sessions.answer`, and `sessions.stop` answer.
- `SessionToolSurface` (`app` or `terminal`): the words for where the user of a
  session is, and the `instructions` of the system prompt for each.
- `SessionToolTargets`: the project, agent, and model that a call names.
- `SessionToolWatch` (with `SessionToolTurnEnd`): what is new in a guided
  session since it was watched: the turns that end, the requests that open, and
  the messages of its shared chat, each once.
- `SessionToolNews`, over `SessionToolWatch`: turns what happens in a guided
  session, as its host reports the turns and lines of the channel, into
  `SessionToolEvent`s, each saying whether a call of the guiding session started
  it (`isWorkOfController`) and whether only the user can decide it
  (`needsUser`). A `request` event that only the user can decide, and that is
  work of the guiding session, also carries it in `userRequest`. The end of a
  turn of the channel is told once the channel closed it. The end of a turn that
  the guiding session stops is not news, unless the turn completed.
- `SessionToolEvent`: a message of the shared chat is a `message` event when it
  is to the user, and a `chat` event otherwise. Both carry it whole
  (`SessionToolChatMessage`), with the label of `SharedChatMessageLabel.route`
  made in the guided session, which alone knows the names of its participants:
  the guide shows every one in its own chat reader. A `chat` event is work of
  the guiding session when the last turn of the channel was, and the message is
  not one that the guiding session wrote. It is never a notice (`isNotice`),
  only something the model is told of (`isToldToModel`).
- `SessionToolNotices`: what the model is told. An event that `isNotice` (about
  work of the guiding session, not only the end of a request, nor a `chat`) is
  held, and one that `startsTurn` (a notice that does not need the user) makes
  `beginTelling()` return the prompt of a turn. So does one that needs the user
  when the host receives it with `startsTurnForUser`, as both hosts do while
  voice is on or Telegram drives the guiding session. At most 20 notices are
  held: the oldest are left out first, requests last, and the prompt says how
  many. Only the last turn end of each session is kept, and a prompt carries
  about 4,000 characters. The latest 10 `chat` messages are held apart: they
  start no turn, take the place of no notice, and get the room that the notices
  leave in the prompt, the newest first. A turn that did not tell them
  (`endTelling(isTold: false)`) holds them again. When the turn starts is the
  host's choice.
- `SessionToolNoticeText`: the words of a notice, for the model and, in a few
  words, for the screen (`screenLine(project:title:label:)`, over
  `screenName(project:title:)`). An answer or a message over 750 characters is
  cut to its first and last 350, and the options of a request to about 900.

**Terminal host.** `TerminalSessionTools`
(`Sources/ZenCODECore/TUI/Chat/SessionTools`) is the host of the terminal, with
surface `terminal` and its own `instructions`. `ZenCODECommandLineRunner` makes
one only for the interactive chat (interactive input, and a terminal on standard
error) of a launch without `--session-link`, so a session opened this way opens
no other.

- **Sessions.** It guides only the sessions it opened, with ids `s1`, `s2`, …
  that are never reused. They belong to the terminal: `/sessions new` and
  `/sessions load` keep them, and when `zen` ends their links close and their
  tabs go on, unless the user closes them (**Closing** below).
- **Calls.** `sessions.open` checks the project, agent, model, and prompt before
  a tab opens (see **Tabs**). `sessions.show` brings the tab forward,
  `sessions.list` asks each session for its own line, and the other calls go over
  the link.
- **Known projects.** `sessions.open` takes the folder of the guiding session and
  those of `KnownProjectFolders` (`Agent/Settings/Store`, `package`): the `paths`
  of each `<support>/projects/*/project.json` of version 1, which the macOS app
  writes, and the `workspacePath` of each `agents.json`. The files are only read,
  and only existing folders outside the support and temporary directories count.
- **Notices.** A notice, and a closed session, writes a row at once
  (`TerminalChatRenderCoordinator.writeSessionNotice`), which waits while an
  answer streams or a menu or panel is open. While the session offers the tools
  (`offersSessionTools`), the events are also held in `SessionToolNotices`. A
  turn that ended, a line that ended without a turn, a question that a call can
  answer, and a message to the user start a turn; a request that only the user
  can decide and a closed session wait for it. While voice is on and not paused
  (`VoiceModeSession.state`, live voice or text-to-speech), or while Telegram
  drives the slot, such a request starts a turn too, so that its answer tells
  the user; the agent still cannot answer it, and one resolved before the turn
  starts is dropped. Without the tools nothing starts and what was held is
  dropped. A request that the Telegram chat asks at once is not held at all.
  The user's requests reach the slot (**Telegram** below) also without the
  tools, since the user decides them, not the model.
- **Shared chats.** While the session offers the tools, `TerminalSessionTools`
  holds the message of each `message` or `chat` event, with its label followed
  by `[project · title]`, sender first as a long label is cut on the right: at
  most `SharedChatReadingBuffer.capacity`, the oldest dropped, and none once the
  tools are off. It wakes the panel loop
  (`TerminalChatRuntimeEvent.guidedSharedChatReady`, one wake at a time, not
  waited for), which takes them all into its `SharedChatReadingBuffer`: so a loop
  busy with a menu never holds back the events of the link. A room observed again
  keeps these messages (`keepOnlyGuidedMessages()`), which do not come back; a
  new or loaded session starts empty.
- **When.** Notices within 500 ms of the first go together. The panel loop starts
  the turn (`TerminalPromptOrigin.notice`, a hidden prompt) once it has no turn
  and no queued prompt, no reply to a Goal or Planner question is awaited
  (`ChatSessionController.awaitsReply()`), and Telegram does not drive the slot.
  While Telegram drives it, the slot's channel starts the turn instead, from the
  `SessionToolNoticeSource` of `TerminalSessionTools`; one turn tells at a time,
  whoever started it.
  It also waits for the live voice, as a text turn drops the results of the tools
  that a voice turn still runs: until no voice turn is open
  (`ChatSessionController.isRealtimeVoiceTurnOpen`) and no live answer plays, and
  a second more. A turn that fails before the model answers keeps its notices for
  the next one; those of a turn that the user stops are not told again. Nothing
  limits how many such turns follow each other.
- **Closing.** Once a chat ended normally, with its status bar stopped and
  before the menu of a Git worktree, `TerminalChat`
  (`offerOpenedSessionsClosureIfNeeded()`) asks, on an interactive terminal,
  whether to close the sessions still open: keep them, the default and the
  answer of `Esc`, or close them. A chat that fails, or that a signal ends, asks
  nothing, and they stay open. From the question on nothing is told of them.
  `TerminalSessionTools.closeSessions(within:)` sends each an `exit` of the link
  (see **Link**), all together, waits up to 10 seconds for each link to close,
  and then closes its tab. tmux, WezTerm, and kitty close it with its process;
  in Terminal.app and iTerm2 a script does (`TerminalTab.closeAfterExit()`),
  which in Terminal.app waits up to 5 seconds for the tab to be no longer busy
  and leaves a busy one open. A session that does not end, and a tab that stays,
  are a row on standard output.
  A `/exit` of `sessions.send` closes one session before that. The host marks it
  before the call (`Session.isExiting`, taken back when the call fails), and
  once its link closes it closes the tab in the same way; a tab that stays is a
  row on screen, or none after the chat has ended.

**App host.** Every session of the macOS app has a `ZenSessionGuide`
(`Sources/ZenApp/Sources/ZenAppSession`), the `sessionToolHost` of its slot, with
surface `app` and its `instructions`. The tools show only while its selection has
`sessions`.

- **Sessions.** It sees every open session of the window but its own. A call
  gives a session its id the first time it sees it, never used again, and only
  those ids name a session.
- **Rules.** A session has one guide (`ZenWindowSession.guidedBy`). Guiding
  starts with the first call that writes (`sessions.open`, `send`, `message`, or
  `answer`); `sessions.stop` needs a session the guide could guide, and starts
  nothing. A guided session guides none, and one that guides, or is opening a
  session, cannot be guided, so notices never go round in a circle. Guiding ends
  when either session closes, or when the guide's selection loses `sessions`;
  `/sessions new` and `/sessions load` keep it
  (`SessionToolNews.followNewSession()`). What a guide that left had queued still
  runs, as nobody's.
- **Calls.** They run in the app's process. `sessions.open` takes the projects of
  the app and the folders of the open sessions, opens a slot without changing
  the selection, and waits up to 3 seconds: an opening that takes longer goes on,
  and its failure is a row and a notice. A prompt goes through the line routing
  of the session, so a session at work queues it. `sessions.send` also takes
  `/exit`, which `sessions.open` refuses as a first prompt: the routing refuses a
  command while a line runs, but `ZenWindowSession.submit(_:origin:)` queues
  this one, so it interrupts nothing. `sessions.answer` takes the requests of a
  turn or of a line the guide sent (`ZenRunningLines` keeps who opened each
  one).
  `sessions.show` selects the session unless the user is writing or the session
  on screen waits for an answer, and brings the window forward unless the target
  waits for something only the user decides.
- **Notices.** The guide keeps a `SessionToolNews` for each session it guides and
  holds its events in `SessionToolNotices`. A notice writes a row in the guide at
  once. One that starts a turn runs it with a hidden prompt, after 500 ms of
  gathering, once the guide is free: no line runs or waits, no turn generates, no
  reply to a Goal or Planner question is awaited, Telegram does not drive it,
  and its live voice is quiet, plus a second. While Telegram drives the guide,
  its channel runs the turn instead (**Telegram** below). As in the terminal, a
  turn that fails before the model answers keeps its notices, and nothing limits
  how many turns follow each other. No notice moves the window. While voice
  follows the guide and is not paused (`ZenWindowSession.isVoiceActive`, live
  voice or text-to-speech), or Telegram drives the guide, a request that only
  the user can decide starts a turn too, as in the terminal, unless the chat
  asks it; `sessions.answer` still refuses it.
- **Shared chats.** The message of a `message` or `chat` event goes to the
  guide's reader (`sharedChat`) with its label followed by `[project · title]`.
  `sessions.read` of a session gives the messages of its own room only
  (`SharedChatReadingBuffer.roomMessages`).
- **Voice.** See *Live voice* under the Compatibility Contract.
- **Closing.** The user's `/exit` in a session that opened sessions which are
  still open (`ZenSessionGuide.openedSessions`: those of `sessions.open`, kept
  when it stops guiding them) or still opening (`pendingOpenings`) sets
  `ZenWindowSession.closeQuestion` and selects the session; while it asks, no
  queued line and no notice turn starts there. `answerClose(_:with:)` closes
  them too, closes the session alone, or cancels. To close them it marks the
  openings (`Opening.isUnwanted`), so each closes as soon as it opens without
  joining the window, and releases the guide first, so their closes are not
  told; then `ZenWorkspaceWindow.closeSession(_:)` closes each and last the
  session itself. Closing the window or quitting asks nothing.
  An `/exit` that is not the user's, as one of `sessions.send`, closes its
  session alone (`requestExit(from:)`): it asks nothing, does not select the
  session, and leaves open those it opened; while the question is on screen it
  does nothing. No queued line starts once the session is to close, and the
  guide is told that it closed, not that the line ended without a turn.

**Telegram.** A guiding session that Telegram drives keeps guiding. Its slot
keeps what the chat asks and where the notices come from
(`ChatSessionHost+GuidedSessions.swift`), and its `TelegramChannel` asks and
tells them while it drives the slot (`TelegramChannel+GuidedSessions.swift`).
`zen --telegram` has no `sessions.*` tools, so none of this.

- **Requests.** `SessionToolNews` sets `userRequest` for a tool consent of work
  of the guiding session, and for the folder access and the menus that a session
  asks during the startup after `sessions.open`. A
  `SessionToolUserRequest` is `nil` for a line of text, an attachment, a menu
  with focus, and a request whose JSON is over 512 KiB, which is never cut, as
  the user would decide on something else: those are decided only in their
  session. The host hands each request to its slot
  (`addGuidedRequest(_:of:named:in:answer:)`, `true` while Telegram drives it)
  and takes it back when it ends, when the session closes, or when it guides
  none (`removeGuidedRequest(_:in:)`, `removeGuidedRequests(of:in:)`,
  `removeGuidedRequests(in:)`). The slot keeps them, oldest first, so that the
  channel asks them when it starts driving, when its route changes, and, when
  one did not reach the chat, at its next message. `/telegram off` withdraws
  them from the chat only.
- **Asking.** A consent and a folder access are permission cards in the queue of
  the channel's permission broker; a menu is asked after the one that waits
  (`ChoiceMenuTurns`). Their titles start with `[project · title]`. A card
  without a reply in 10 minutes is a refusal; a menu does not expire. A folder
  whose *Always* is saved is granted without asking, and an *Always* given for a
  folder in the chat is saved in `permissions.json` by the guiding `zen`, not as
  the terminal's trust of the folder. A request that ends elsewhere while the
  chat shows it is followed by `[project · title] no longer waits for your
  answer here.`
- **Answer.** What the user did in the chat is a `SessionToolUserAnswer`, made
  only there: no `sessions.*` call can make or give one. The terminal sends it
  over the link (`SessionLinkPeer.sendDecision(_:forRequest:)`, `decision`
  below), and the app resolves it in the slot of the guided session, both with
  `requestAnswer` as the user's own answer. The first answer wins, and a late
  one is ignored. An *Always* for a tool is saved by the session that asked.
- **Notices.** The host gives the slot a `SessionToolNoticeSource`
  (`setNoticeSource(_:in:)`) and calls `noticesAreReady(in:)` when it has
  notices. The channel starts a hidden turn on its route once it is free: no
  task of its own, no generation, no queued prompt, no turn still closing, no
  question that takes the next message or a tap (a permission card does not
  hold it back), and no awaited Goal or Planner reply. It asks `begin` for the
  prompt and calls `end` with how the turn ended: `.told`, `.failed` (before the
  model answered: nothing is tried again until a new notice), or `.notStarted`
  (tried again once the channel is free again, or told by whoever drives the
  slot by then). The shared chats of the guided sessions are not relayed to
  Telegram: a message to the user is a notice.

**Link.** `Sources/ZenCODERuntime/Runtime/SessionLink` is a local channel
between two `zen` processes of the same user: the one that guides sends
`sessions.*` calls, and the other runs them and sends news back. All of it is
`package`. The `zen` that guides creates a `SessionLinkInvitation`, takes its one
`SessionLinkPeer` with `accept(timeout:)`, and sends each `SessionLinkCall` with
`call(_:)`. The invited `zen` connects with
`SessionLinkClient.connect(path:handler:)` and runs the calls. An invitation is
for one peer, and no `zen` stays listening. The invited `zen` gets the path of
the socket with `--session-link PATH` (`AgentConfiguration.sessionLinkPath`), an
internal option that is not in the help and is for the terminal chat only, also
with `--tui` and `--worktree`. `sessions.open` of the terminal creates the
invitation and starts such a `zen` in a new tab (see **Tabs** below).

- **Guided terminal.** `TerminalSessionLink`
  (`Sources/ZenCODECore/TUI/Chat/SessionLink`) serves the calls on
  `ChatSessionActor`, beside the panel loop and not through its FIFO, so a call
  can read, answer, and stop while a menu is open. Only a prompt, `/exit`
  included, goes through the queue of the loop (`TerminalPromptOrigin.link`); the
  terminal shows that it comes from the other session, and the user's draft and
  staged attachments stay.
  `sessions.stop` asks no confirmation: it stops the turn with its sub-agents and
  closes the card of `Esc`; without a turn it cancels only a waiting request that
  a call could answer. `sessions.open` and `sessions.show` are not served. During
  the startup `sessions.list` and `sessions.status` answer, `sessions.send` is
  held until the loop consumes its events, and the other calls are refused. While
  Telegram drives the terminal, `sessions.send`, `sessions.message`,
  `sessions.answer`, and `sessions.stop` are refused. A `decision` of the link
  resolves its pending request, also one that only the user can decide and
  during the startup, and the terminal's question closes; one that comes too
  late is ignored. A link that cannot connect,
  or that ends, is only a notice, and a terminal without the panel closes it. While
  the link is open the status bar shows `🔗` (`TerminalStatusBar.guidedGlyph`),
  after the full-access dot and the voice.
- **Exit.** An `exit` of the link ends the chat as `/exit` does
  (`TerminalInteractivePanelLoop.exitFromLink()`): the queued prompts are
  dropped, the running command is cancelled with its menu, the card of `Esc`
  closes, the turn stops with its sub-agents, and every waiting request is
  refused, also those only the user can decide. The loop then ends its normal
  way, and the link closes only once the chat has ended. One that comes during
  the startup takes effect when the loop starts. A `/exit` sent with
  `sessions.send` waits in the queue like any prompt, so it interrupts nothing,
  and once it runs ends the chat in the same way.
- **News.** `TerminalSessionNews` reports what happens in the session to a
  `SessionToolNews`, and sends the guiding `zen` the `SessionToolEvent`s it
  returns. The work of the controller is what the link started.
- **Requests.** With `--session-link` the terminal's slot has
  `publishesState: true` and `ChatSlotDescriptor.mirrorsRequests`: every
  incarnation has a `ChatPendingRequestHost` that also asks the terminal's own
  host (`channelHost`). What the session asks that host is then both on the
  terminal and in the snapshot, and the first answer or refusal wins.
- **Permissions.** The user account is the trust boundary; the link has no other
  authentication. The socket is in a folder `zen-link-<pid>-<random>` of
  `<support directory>/links` that only the user can open (mode 0700). It is not
  in a temporary directory, where a sandboxed command could replace it. The
  folder and the socket are removed when the peer greets, or when the invitation
  is cancelled, times out, fails, or is released, and a new invitation removes the
  folders that ended processes left behind. The invited `zen` connects only to
  such a folder of its own user, and neither side passes the socket to child
  processes. A call
  can answer (see `SessionToolAnswer` above) a menu or a question only of a turn
  that the panel loop runs, also one the user started, or of a command that the
  link sent (`ChatRequestOrigin.allowsSessionTools`): those of the user's
  commands and of the startup are the user's, and so is a multiple choice menu
  with focus (`ChatPendingRequest.Kind.isUserOnly`). A `decision` is not a call:
  it carries only what the user did in the Telegram chat of the guiding `zen`,
  and may give a consent. Keep it so: no `sessions.*` call may make one.
- **Format.** A frame is a 4-byte big-endian length and that many bytes of JSON,
  at most 1 MiB in each direction. `type` names the message: `hello` (`version`;
  the first one, from the invited `zen`), `call` (`id`, `tool`, `session`,
  `arguments`), `cancel` (`id`), `result` (`id`, `text`, `isError`), `event`
  (`event`: `kind`, `title`, `label`, `text`, `request`, `needsUser`,
  `isWorkOfController`, `chat`, `userRequest`), which the invited `zen` sends
  and nothing answers, `decision` (`request`, `answer`), by which the guiding
  `zen` sends what the user decided about a `userRequest`, and `exit` (no
  fields), by which it asks the other one to end. Nothing answers these two: the
  end of the request is an event, and the close of the link says that the other
  `zen` is done.
  The `kind` of an event is `turnEnded`, `lineEnded`, `request`, `requestEnded`,
  `message`, or `chat`; `chat`, of the last two, holds the shared-chat `message`
  whole and its `route`. The guiding `zen` keeps at most 64 events that it has
  not read. The version is 1, and another one ends the invitation. A message with
  an unknown `type` is ignored (so a `zen` without `exit` goes on), and data that
  is not a message closes the connection. A result that does not fit in a frame
  comes back as an error. Calls may run at the same time. A call waits at most
  25 seconds; then, or when its task is cancelled, the guiding `zen` sends
  `cancel`. After a call that timed out or lost the connection, the action may
  have been performed.
- **Limits.** `sessions.status` misses the closing notices of commands that the
  terminal writes by itself. The questions of `/feature` and the closing menu of
  a Git worktree are not published, so a call sees neither. As `Esc` does,
  `sessions.stop` leaves the background jobs of `local.exec` running. The path of
  the socket must fit in 103 bytes, or the invitation fails.
- **Tabs.** `Sources/ZenCODECore/TUI/SessionTabs` opens the other `zen`.
  `TerminalSessionOpener` recognizes the terminal, creates the invitation, opens a
  tab that runs this `zen` with `--working-directory`, `--session-link`, and
  `--agent` and `--model` when given, and waits 30 seconds for it to connect. The
  user stays on their tab; `TerminalTab.show()` brings the new one to the front. A
  tab that does not open, and a cancelled task, cancel the invitation; a `zen` that
  does not connect leaves its tab open, and the error says to look at it. Of the
  environment only `ZENCODE_SUPPORT_DIRECTORY` is passed on (through
  `/usr/bin/env`), never a key or a secret.

  - **Terminals**, in the order in which the environment is read: tmux (`TMUX`);
    without it nothing over SSH (`SSH_CONNECTION`, `SSH_TTY`); WezTerm
    (`WEZTERM_PANE`); kitty (`KITTY_WINDOW_ID`); on macOS iTerm2 and Terminal.app
    (`TERM_PROGRAM`). Elsewhere the error names them.
  - **Arguments.** Names of folders, agents, and models never become commands.
    tmux, WezTerm, and kitty get them as arguments, without a shell; for tmux a
    final `;`, which would end its command, is escaped, and so is every `#` of the
    `-c` folder, which tmux expands as a format where `#(…)` runs a command. iTerm2
    and Terminal.app get a line typed into the user's shell (zsh, bash, or fish):
    a space, `clear;`, and every argument in single quotes, with quotes and
    backslashes outside them; a line break or another control character is refused.
  - **Terminal.app** has no scripting command for a tab, and a simulated Cmd-T
    needs the Accessibility permission, so `zen` uses the service *New Terminal Tab
    at Folder*, then goes back to the previous tab and app and types the command in
    the new tab. Without the service it opens a window instead.
  - **Permissions.** macOS may ask the Automation permission of the terminal to
    control iTerm2 or Terminal.app (System Settings > Privacy & Security >
    Automation). kitty needs `allow_remote_control` and `listen_on`: without a
    socket `kitty @` would talk through the terminal whose input `zen` is reading.
  - **Limits.** `show()` does not raise the terminal over the other apps with tmux
    and WezTerm. kitty expands environment variables in the folder a tab starts in,
    though not in `--working-directory`.

## Delegated Turn Events and Cancellation

`DirectSubAgentRuntime` tells the live turns of the delegated agents to one
presentation handler (`DirectSubAgentStreamEventHandler`), and can cancel one
turn without closing its agent. Only ACP uses either, for a client that reads
[child sessions](#acp-protocol-versions): the terminal, Telegram, the macOS app,
and any other ACP client get the snapshots and the tool events.

**Events.** A turn is a `turnStarted`, with what it answers (`TurnPrompt`: the
prompt of `agent.create`, live messages, or any other queued prompt), then its
`thought`, `content`, and `contextWindow`, then a `turnEnded` with its outcome.
All of them carry the `executionRevision` of the agent's snapshot. The tool
calls keep their own handler (`DirectSubAgentToolEventHandler`).

- The work loop awaits both handlers for every event, so text, reasoning, and
  tools arrive in their real order, nothing queues up, and a slow handler holds
  the agent back.
- Start and end come in pairs, whatever happens in between (a retry of the
  provider belongs to the same turn), and the end is told before the next turn
  starts, but for a task attempt that fails: that agent can start another turn
  while the end is told, so a reader compares the `executionRevision`. A turn
  whose task attempt is over is refused before it starts, and is not told.
- When the end is told, the snapshot already has the final state of the turn.
- A close tells nothing, and nothing follows it: the snapshot reports it. A
  standby agent that its last turn releases is told the end of that turn first.
- A handler installed during a turn hears of that agent from its next turn on.

**Installation.** `AgentCoreSessionRunner.updateSubAgentStreamEventHandler(_:)`
(`package`) keeps the handler and gives it to every backend it builds, before
every prompt, and when a live voice is attached, as it does the tool one. Unlike
that one it is not given to the agents' own backends, which create no agent.
Without a handler (`nil`, the default) the runtime does nothing more per event.

**Cancelling a turn.** `cancelSubAgentTurn(id:rootSessionID:)` stops the turn of
an agent without a task, drops the prompts queued behind it, and returns the
`executionRevision` that ends: that of the turn in flight, or of the queued one that
starts only to end. It returns `nil`, and changes nothing, for an agent that does
not work, belongs to another root session, or works on a task: the last one is
closed instead, with `closeSubAgentIfWorking(id:rootSessionID:)`, which reads in
the step that closes the agent whether there is a turn to cancel, and otherwise
returns `false` and closes nothing. The agent ends as after a completed turn:
`idle`, with the error `Turn cancelled by the operator.`, its backend and its
session kept, and its taskless reservation released, so the root session can
activate a task graph. A live message left in its mailbox, or a prompt that comes
after the cancellation, starts a new turn; the reservation then lasts until that
turn ends. A turn has one outcome: a response that is already there wins over the
cancellation, and any error thrown after it counts as the cancellation. A queued
agent, or one whose turn has not reached the model yet, ends that turn without
calling the model.

A tool call that fails because of the cancellation says so
(`DirectSubAgentToolEvent.isCancelled`). The end of a call can be told long after
it, because read-only calls that run together are told together, so its result
records whether the turn was already cancelled when it ended
(`DirectAgentToolResult.endedAfterCancellation`, in memory only).

**Identity.** `AgentSnapshot.workingDirectory` is the directory the agent's
session was created with, `DirectExecJobRecord.agentID` the delegated agent that
started a background job, and `DelegatedAgentContext.agentID` (a task-local, in
`package`) the agent whose turn is running, for the code its tools reach without
a parameter that names it.

## Telegram Single-Owner Routing and Persistence

Telegram routing is an authorization boundary, not presentation state. Schema 2
persists one global private-chat identity in `settings.json`; routes describe only
the owner's sessions (terminal and ACP) and their optional private topics:

```json
{
  "telegram": {
    "enabled": true,
    "botToken": "…",
    "linkedChatID": 42,
    "linkedChatTitle": "…",
    "ownerUserID": 7,
    "routingVersion": 2,
    "routes": [{
      "topicID": 12,
      "roomID": "room-id",
      "lifecycle": "active",
      "generation": 1
    }]
  }
}
```

This is the manifest as `AgentSettingsManifestStore` reads it. Where the system
has a secret store, `botToken` is not in the file (see
[Settings and Secret Storage](#settings-and-secret-storage)).

`TerminalTelegramSessionRouter` accepts ingress only when both the private chat
and sender match `(linkedChatID, ownerUserID)`. It serializes route create,
close, resolution and validation; each mutation persists its normalized
draft before publishing it in memory. A lease retains the complete
`(chatID,userID,topicID?,roomID)` key and route generation, so suspended work
cannot cross an owner, session, lifecycle or generation change. A closed exact
topic stays closed. A missing or deleted topic may use the unique active
`topicID: null` fallback. Groups, supergroups, member lists and per-route ACLs
are unsupported and fail closed.

There is no schema-1 compatibility or runtime owner claim. Any non-schema-2,
ownerless or incoherent configuration is inactive and must be paired again.

Reply targets must name the same room. Text prompt origins retain the complete
route key through the TUI queue, and Bot API persistent sends carry the matching
`message_thread_id`. Stop-generation updates contain no reliable user identity:
they can only request cancellation of a locally owned `(route,draftID)` and are
never authorization evidence. Native drafts are optional private-chat UX. No
Mini App or web deployment is part of this architecture.

Topic mode uses the private-chat topics of Bot API 9.3 (`message_thread_id` in
a private chat, and `has_topics_enabled`, which `getMe` reports) and 9.4
(`createForumTopic` in a private chat), and requires Threaded mode, enabled for
the bot in @BotFather. In topic mode each attached session has a topic of its
own, whose route carries its `topicID` and `roomID == sessionID`; otherwise the
link is in legacy mode, on the `default` route without a topic that every
attached session shares. One rule decides which sessions a route serves
(`TerminalTelegramRouteKey.admits(roomID:)`): a route bound to a session's room
serves that session, and the `default` route serves every session; the
ingress of a message, the topic-less route the channel resolves for its link
at attach, and the binding of the shared-chat relay all apply it, and a route
bound to another session's room serves none of them. On attach a channel reuses an active route of its
session (`activeRoute(forRoomID:)`); otherwise, when the bot has Threaded mode,
it creates a topic, and General is told once, only when the topic is created;
otherwise, and also when the creation fails, it falls back to legacy mode.
A new or loaded session in a slot Telegram drives, which only a host app can
start (the terminal and ACP refuse `/sessions` meanwhile), rebinds the same
topic to the session it switches to (`rebind(_:toRoomID:)`: the generation
advances by one, so the previous lease no longer validates) and renames it with
`editForumTopic`.
Detach and shutdown close the topic's route in the router and prune the
inactive routes down to 32 (`prune(keepingInactive:)`, which never removes the
route without a topic or an active route), without `deleteForumTopic`. As a
consequence, after `/telegram off` and `/telegram on`, or at a new launch, a
session receives a new topic, and the old one stays in Telegram.

In topic mode a message in General, or in a topic no route knows (which falls
back to the route without a topic), is handled by every attached session,
which answers in the topic the message came from without moving its own link
there; a message in the topic of a session reaches that session only. The
permission replies on such a shared route follow the rule
recorded under [Compatibility Contract](#compatibility-contract). Drafts carry
the route's `message_thread_id`, as persistent sends do. The persisted format
is unchanged: schema 2, `routingVersion` 2, and no new key.

## Consumer Migration Note

The core no longer names optional features; see
[Core and Optional Features](#core-and-optional-features) for what installed
features keep doing until they are updated. For source integrators,
`DirectToolExecutor.destructiveGatedToolNames`,
`ChatToolConsentAuthorizer.gatedToolNames`, and
`LocalExecPermissionAuthorizer.gatedToolNames` are removed: the authorizers ask
every request they receive, whatever tool it names, unless an earlier decision
covers it. `FeaturePersistentRequest.Operation` has the new cases `preflight` and
`cancel`.

The interactive setup now starts only with `zen --setup`. The terminal command
`/setup` was intentionally removed and answers as an unknown command.
Every mode except ACP stops, with exit status 1 and the message ``ZenCODE is not
configured. Run `zen --setup` to configure it, then start zen again.``, when the
required configuration is missing or invalid, instead of opening setup. In the
ACP wire contract, the `zencode-setup` terminal authentication method (name
**Set up ZenCODE**) now publishes `args: ["--setup"]` instead of `[]`, and the
`auth_required` (-32000) message names `zen --setup`; the method id, name, and
type are unchanged.

The remaining root library products and imports, `zen`, and generated
Builder-feature wire and persistence contracts remain compatible. The former
`ZenCODESetup` product was intentionally folded into `ZenCODECore`; consumers
that imported it must depend on and import `ZenCODECore` instead. The former
root `XcodeToolsFeature` product was also intentionally removed: consumers must use
the standalone optional package rather than importing its implementation.
The former optional `search-tools` package was folded into the core as well:
its tools are now core tools implemented in `LocalToolsSupport`, and
`zen --install-features search-tools` is refused (see the `search-tools`
migration under Compatibility Contract).
Optional feature executables
are no longer installed beside the `zen` binary or built by the root package.
Install the desired package with `zen --install-features [id,id,...]` (or select
it in setup) before selecting its tools. Installed catalog packages use the
same `~/.zencode/features/<id>/` layout and feature manifest behavior as a
Builder-created local feature. `ZenPackageMetadata` remains an internal
implementation detail.

The terminal-rendering concurrency migration is an intentional source-level
exception: `TerminalChat` operations that may render or update terminal UI are
async and callers must await them. Observable CLI output remains compatible;
the actor boundary prevents independent tasks from mutating formatter, cursor,
overlay, or status-bar state concurrently.

The public APIs of `ToolCore`, `FeatureMCPBridgeKit`, and `ZenCODECore` that had
no callers were intentionally removed, as an announced source-level exception
to Migration Rule 7 below. Several were compatibility wrappers, such as
`JSONValue.encoded()` and `MCPTransportCodec.nextMessageBody(from:)`. The
`### Removed` entries under `## [Unreleased]` in
[CHANGELOG.md](../CHANGELOG.md) list each removed symbol and its replacement.
The output of `zen`, the ACP wire, the `--list-tools` and `--invoke` JSON, and
the persisted formats remain compatible. The feature scaffolds that the Builder
generates use none of the removed symbols: they already use
`FeatureProcessProtocol` and `FeatureListToolsResponse`. A feature generated in
the past that used any of the removed symbols must migrate to the replacements
listed there.

## Migration Rules

1. Make test imports direct in `Package.swift`; do not rely on transitive test
   dependencies.
2. Replace `#filePath` parent-count assumptions with a package-root resolver
   before moving source or test files.
3. Keep mechanical moves separate from behavioral fixes. A moved file should
   preserve public symbols and observable output.
4. Update source paths, package excludes, feature registry entries, scripts,
   and their parity tests in the same change.
5. Preserve existing test suite names during the first relocation so filters
   continue to work.
6. Retire aliases, facades, and legacy paths only in a later compatibility
   release after consumer and persisted-state migration coverage exists.

## Validation Gates

Every structural checkpoint must at least build the affected target and run its
focused tests. Before a release, resolve only from the tracked
`Package.resolved`, validate the root package graph, build `ZenCODECore`, run
the complete non-live root test suite with `swift test`, which runs every suite
in parallel, and build the release `zen` product. An optional feature change
additionally builds its own `Sources/Features/<Feature>` package (with an
isolated scratch directory) and checks its `--list-tools` output after
installation, and runs `swift test --package-path` when the package declares a
test target; a ZenApp change builds `Sources/ZenApp`, which has none. A change to
a `feature-distribution.json` regenerates the catalog, and
`CoreFeatureSeparationTests` keeps feature names out of the core.
`Scripts/test-all.sh` runs the tests of every package that declares a test
target in parallel, the root package included. Validate shell syntax
with `bash -n Scripts/*.sh`, and finish with `git diff --check`.

The version/release contract is documented in [release.md](release.md): a
`vX.Y.Z` tag must equal `ZenPackageMetadata.version`, and release installers
receive the same immutable tag or full commit SHA through `--ref`. The tracked
GitHub Actions workflow mirrors the ordinary macOS/Linux non-live gate; network
and installer execution remain dedicated validation tasks rather than routine
checks for a layout-only change.

## Subscription catalog persistence

Authenticated setup-only subscription discovery is described in
[subscription-catalogs.md](subscription-catalogs.md). Catalog schema 1 is a separate
private account/login-scoped cache and never owns runtime selection. Credentials
add an optional Anthropic `catalogScopeID` UUID for OAuth login lineage; legacy
credentials remain decodable. Generation overrides add optional
`subscriptionThinkingMode` metadata (`adaptive`, `enabled`, `disabled`), leaving
legacy manifests unchanged. These additive fields must survive settings round
trips; cache contents contain no tokens or token hashes. Only setup may select
new discovered models, and existing saved manifests are not silently replaced.

## ACP protocol versions

The bridge speaks ACP v1 and v2. One connection speaks one of them, and
`initialize` selects it (`ACPProtocolVersion`). The v1 wire is a compatibility
surface that v2 does not change. The `ACP:` entries of this document describe
v1; what a v2 client sees is in [ACP v2](zen.md#acp-v2).

**Boundary.** There is one session logic, and it produces v1 shapes. v2 is
decided at the edges:

- Requests: `handleV2Message` routes them to handlers of their own. These check
  the v2 parameters and call the shared code that creates, restores, runs, and
  closes a session.
- Updates: `ACPWriter.sendSessionUpdate` translates them with
  `ACPV2SessionUpdateEncoder`, which is pure and idempotent.
- What a v1 shape cannot say is built where the data is: a diff from its
  `FileChangeArtifact` (`ACPV2FileDiff`), the `cancelled` status of a plan entry
  (`ACPTaskPresentation`), and the permission request
  (`ACPConsentHost+V2.swift`).
- The turn is the same. `ACPTurnReply` is the one point where the client is told
  of it differently: v1 answers `session/prompt` when the turn ends, v2 when its
  message is inserted.

**Owners.** The state lives on the bridge actor.

- `ACPPromptQueue` holds the prompts whose message is not inserted yet. A prompt
  joins it in the first synchronous step of its request and leaves it once;
  whoever takes it out answers its requests. The wait for a busy host is
  `ChatSessionHost.reservePromptWhenAvailable(in:)`, without polling. A prompt
  for the live chat leaves it for its delivery
  (`ZenCODEACPBridge+SharedChatMention.swift`): the handle of an agent is looked up
  while it is in the queue. Once it left, no cancellation reaches it, and a retry
  with its key still joins it. The turn that has the coordinator read it
  (`ZenCODEACPBridge+CoordinatorChat.swift`) then takes a place of its own, which a
  cancellation drops.
- `ACPSessionActivity` (`SessionState.activity`) is the source of every
  `state_update`: the foreground work, the wait for the user, the last stop, and
  the background tool calls, child sessions, and terminals. It is a value that
  writes nothing; `presentActivity` writes it. Each child session has one too.
- `ACPChildSessions` (`SessionState.childSessions`) holds the delegated agents as
  child sessions: where each is shown, what its parent said of it, its activity,
  and the ids of its tool calls (`ACPChildSession`, `ACPChildToolCalls`). It is
  the one way in for everything that is told of them: the turns and the text the
  runtime streams (`DirectSubAgentStreamEvent`, followed only on a connection
  that `exposesChildSessions`), the tool events, the permission requests, the
  terminals, the shared chat, and the snapshots. It writes nothing: each change
  adds messages to one queue, whose order is the order on the wire. Where an agent
  is shown is decided by the first snapshot that has it and never changes; one
  whose absolute directory is not known, or that is already closed, stays in the
  rows, as on v1. An agent that disappears from the snapshots without
  having been closed was interrupted: its backend shut down, as when another
  session replaces it. Beyond 256 agents that are gone it forgets the oldest, but
  not one whose processes still run. The writer forgets the same ones, during a
  replay only once it has written the last messages it holds of them.
  `ACPChildSessionID` is the one place that knows the form of a child id:
  `<root session>#<agent id>`.
- `SessionState.childPipelines` holds an `ACPPromptUpdatePipeline` for each child,
  which joins the streamed text and gives each message its id, as the one of a
  prompt does for the root.
- `ACPSessionTerminals` (`SessionState.terminals`) holds the background processes
  the client knows, and how much of each one's output it has. It holds no output:
  the runtime keeps the last 2 MB of each process, and an update is built from it
  when its turn to be written comes, so a slow client neither slows a process nor
  grows a queue. The secrets of ZenCODE are hidden in that output, as in a poll
  (see [Secrets in tool results](#secrets-in-tool-results)). The jobs come from
  the `DirectExecJobRegistry` of the runner, which every backend it builds, and
  every delegated agent's, reports to: a job carries its root session, and its
  end is seen also when its backend is gone.
- `ACPUserMessageLedger` (`SessionState.userMessages`) holds the message ids and
  idempotency keys. The runtime history knows neither, so the ledger pairs them
  with it by the text the model received, from the last message backwards,
  because a compaction drops the oldest. A message it is not sure of gets no
  id. It settles when a turn ends, never while one runs. Of a message to the live
  chat that no turn of its own reads, which the history never holds, it keeps only
  the key, and the message in flight stays that of the turn that runs.
- `SessionState.promptedSharedChatMessageIDs` names the messages to the live chat
  that are being sent. The client shows them as `user_message`, so whoever reads
  the room first puts them only in the rows of the agents. The sender does it as
  soon as the room has the message, because nothing reads the room while no
  prompt runs, and drops the id in the same step. It matters only for an agent
  without a child session: any other gets a `session_message` in its own.

**Order on the wire.** A change must keep these.

- Prompts are inserted in the order their lines arrived: the input loop runs on
  the bridge (`serve(_:)`), where each handler reaches its first suspension before
  the next line is read, and the v2 dispatch does not suspend before the handler
  runs. A message to the live chat overtakes the prompts that wait for a turn,
  and never another such message.
- Insertion writes the response with `messageId`, then `user_message`, then
  `running`. No JSON-RPC error follows it.
- A message to the live chat is inserted after the room took it. While foreground
  work runs, a turn that is ending included, no state is written with it, so
  this is the only `user_message` that comes between `running` and `idle`.
  Otherwise a message to a sub-agent is a whole interval, `running` and `idle` with
  `end_turn`. Which of the two, and its place in `writeInActivityOrder`, is one
  synchronous step.
- After a message the coordinator reads (`@coordinator`, `@all`) inserted while
  nothing runs, the next state is the `running` of the turn that reads it
  (`ACPSessionActivity.expectTurn()`): a change of the background, such as an
  agent the message woke up, waits for it, because an `idle` there would read as
  the end of the turn. A turn that does not come, because it was cancelled, leaves
  a whole interval (`giveUpExpectedTurn(_:)`).
- Before `idle`, a turn writes its plan, its sub-agent rows, and a final status
  for each tool call of the main agent left open. That `idle` precedes the next
  turn's message.
- The `idle` of a turn that was cancelled follows the end of every sub-agent that
  stops with it (`waitForStoppedAgents`): its last state, the mirror, its row, and
  the plan with its task cancelled. No state of the root decided after the
  cancellation lists it until then. Work that comes to it afterwards is in the
  background.
- States are written in the order the activity changed (`writeInActivityOrder`).
  The final update of a row precedes the `state_update` that drops it from
  `background`. The writer of the sub-agents (`writeSubAgentPresentation`) takes
  what they owe, its place among the states, and the place of the state that
  follows from it, in one synchronous step: no state names a row or a child that
  is over.
- A child session is announced before anything that names it:
  its updates and requests, a row that links to it, a `session_message`, a
  `background` list.
- In a child, what a turn answers precedes `running`; its text, its calls, each
  with a final status, and the end of its permission requests precede `idle`.
  Every state of a child is followed by its mirror in the parent
  (`subagent_update.state`), and by the state of the parent when its background
  changed, before the next one. Two executions always have an `idle` between
  them.
- The end of a child's turn, its mirror, and the final row of the execution are
  written together, and then the state of the root that names neither. Whoever
  tells the end first, a snapshot or `turnEnded`, ends both in one synchronous
  step (`applySubAgentSnapshots`): a row whose execution the child still shows
  running waits for it.
- `capabilities` is `{"cancel": {}}` from the announcement of a child until its
  agent is closed, and then `{}`, after its last `idle`.
- A `terminal_update` precedes the first `state_update` that lists its terminal,
  and the one with `exitStatus`, after all of the output, the first that does not
  (`writeTerminals`). A turn looks at the processes before its `idle`, so that
  list names the ones it started.
- `session/close` writes what a replay held back, `idle` for a cancelled turn,
  and the end of the background processes it stops (`stopBackgroundProcesses`),
  before its reply, and nothing of the session after it.

**What a client sends for a child.** Only `session/cancel`
(`ZenCODEACPBridge+ChildSessionRequests.swift`), and `terminal/cancel` for a
terminal the child shows, which needs no agent any more
(`ACPSessionTerminals.cancellableJob(ofTerminal:agentID:)`). The dispatch refuses
any other request with the form of a child id with `-32602`, before its handler
runs. `session/cancel`:

- An agent without a task ends its turn alone (`cancelSubAgentTurn`) and takes the
  next message in the same child session.
- An agent on a task ends with its turn, so it is closed
  (`closeSubAgentIfWorking`). The runtime decides in the step that closes it
  whether there is a turn to cancel: one that ended by itself meanwhile closes
  nothing. The task attempt becomes `cancelled`.
- The bridge tells nothing by itself: the outcome of the turn is the one the
  runtime tells, so a cancellation that comes after the end changes nothing. A
  call that the cancellation stopped is `cancelled`, also when the runtime
  reports it as failed; one that ended before keeps its status.

**What a cancellation of the root covers.** The agents its turn waits for with
`agent.wait` stop with it (`ZenCODEACPBridge+AwaitedAgents.swift`), each by the
rules above (`stopSubAgent`); the ones in the background go on.

- `ACPSessionActivity` knows who they are. `takeAwaitedAgents` takes them in the
  synchronous step that decides what the cancellation covers, because the end of
  the turn ends the wait. A wait that begins after it covers nobody, and a second
  cancellation finds none. It also keeps them out of the background until
  `didStopAgent`.
- The turn stops first, so that its model does not go on from the end of the wait,
  and then the agents, all at once.
- Each is waited for until the client was told of the end of the execution that was
  cancelled, or of the one that was ending by itself: not until the agent rests,
  because new work can have come. The wait reads the snapshots of the runtime, which
  say also that an agent is gone, and never needs the client. An agent whose tool
  does not return holds the turn as a tool of the turn does, and a close frees it.
- `session/close` takes none of them: it ends the turn, and then every agent.
- A turn from Telegram stops alone, because the bridge does not follow its tool
  calls and does not know whom it waits for.

**Child sessions on v1.** `exposesChildSessions` is decided by `initialize`: always
on v2, and on v1 when `clientCapabilities.subagents` is an object. A repeated
`initialize` changes it only while no session is open, so the agents of a session
are told in one way. Where it is `false`, nothing of the above runs: the stream
handler is not installed, `childSessions` stays empty, and the writer keeps nothing
of a child, so the form of an id, which it reads for every request, changes
nothing. The wire is the one of before child sessions, which
`ACPV1WireIdentityTests` compares with a recorded one. Where it is `true` on v1, the
same code runs, and these are the only differences:

- `ACPChildSessions` writes no `state_update`: the mirror in the parent is the state,
  without `background`, and `ACPSessionActivity` counts nothing behind the
  foreground. A call that does not end by itself is `failed`.
- The activity of the root is not told. It follows the prompt that runs and its
  `agent.wait` only to know which agents stop with it (`followForegroundWork`,
  `followWait`), and the `cancelled` answer of the prompt stands for the `idle`.
- The writer holds nothing back and withdraws nothing. `cancelRequests` still ends the
  requests on this side, so a late answer finds nobody, and `ACPConsentHost` ignores
  the one that meets the cancellation. A request of a child that was never announced,
  or whose root closed (`endChildSessions`), is refused before it is written.
- `restoringChildSessions` surrounds the `session/load` and `session/resume` of a live
  session. It has the writer forget the children, so each is announced again before
  anything that names it, and once the request is answered, or failed, it
  announces them as they are (`repeatCurrent`). What arrives before the
  response of a load is history for the client, so until then the writer leaves
  `state` and `capabilities` out of every announcement (`beginLoad`, `answerLoad`);
  an agent that ended meanwhile is therefore told after the response too. Two loads
  can overlap: each has its own mark.
- `ACPClientFileSystem` asks in the child session of the agent whose tool runs, which
  `DelegatedAgentContext.agentID` names, once the client knows it.

**The runtime waits.** The runtime awaits what it tells of a delegated agent, and
the agent with it, so an agent streams as fast as the client is told and no queue
grows. The same holds for every write that takes a place in the order above.
Nothing in these paths may wait for the turn of an agent, for an answer of the
client, or for the end of the session: a permission request is written after
them, by the tool that asks.

**The writer and replay.** `ACPWriter` owns what only the output order can
decide.

- A session and its children are one tree: what it holds, drops, or ends is kept
  by the id of the root, so the messages of all of them keep one order.
- Between `beginReplay` and `endReplay` it holds the live updates, `_zencode/*`
  notifications, and requests of the tree, then writes them in arrival order.
  `sendReplayUpdate` writes past the hold.
- It remembers how each child was announced, and the turn it runs
  (`ACPChildAnnouncements`). A client that resumes the root forgets its children,
  and what was already on its way to the writer cannot know it: the writer puts the
  announcement of a child before the next message that names it, without
  `capabilities` and `state`, which only `presentCurrentActivity` reports as
  current.
- A replay begins with the children, in one step (`replayChildSessions`): every
  announcement, because a message can name any child, and then, for each, the turn
  it runs, its `replay_complete`, and a `notice` when it ended turns, which are
  recorded nowhere. An agent that is closed has only its title and description. A
  child announced for the first time between `beginReplay` and the answer of the
  resume (`answerReplay`, `failReplay`) has its marker right after that. As long as
  that lasts, and not only while messages are held, `beginReplay` refuses another
  replay of the session.
- Messages that no turn will answer are not repeated, and the `notice` covers them:
  those of an agent that is closed, that failed for good (its task attempt ended
  with it), or that was refused the turn they asked for
  (`ACPChildSession.leavesMessagesUnanswered`).
- `capabilities` and `state` follow the marker of the parent: they are written
  after `endReplay`. The current announcement has `cwd: null` when the directory of
  the agent is gone, and the first snapshot that finds it back reports it again.
- When the resume of an open session fails, the client has dropped the state and the
  `capabilities` of the children: they are written again, after the error and what
  was held.
- An agent that is closed asks nothing more: its pending requests are withdrawn
  before its `idle`, and later ones are refused (`cancelRequests(sessionID:forGood:)`).
- When a session closes, or the resume of one that was not open fails,
  `endSession` drops what is held, withdraws the requests, and writes nothing of
  the session until a resume opens it again (`openSession`).
- It records what it wrote of the running turn (`ACPV2LiveTurn`). The runtime
  history holds no streaming text, running tool call, or live id, so the replay
  takes the ended turns from the history and repeats the running one from this
  record. A `user_message` opens a turn only when the last state is `idle`: one
  for a sub-agent, sent meanwhile, has its place in the turn and its own id. A
  child has a record of its own, which a `session_message` or an active state
  opens, and `idle` empties.
- A close waits for the replay in progress (`waitForReplayEnd`).
- When the task waiting on a request is cancelled, it withdraws the request with
  `$/cancel_request` (v2 only).

**Persisted format.** A session ACP saved may hold `userMessages`
(`TerminalSavedUserMessage`: the `position` in the saved `history`, the
`messageID`, and an optional `idempotencyKey`). The key is omitted when there is
none, so other files encode as before and no version changes. A v1 connection
that restores and saves such a session keeps the records. Idempotency keys are
stored in that file, and are never logged or sent.

## ACP standard presentation and operation evidence

ACP projects the current `SessionTaskOrchestrator` snapshot as a complete standard
`plan`, using its event stream as invalidation (including delegated mutations),
not as a second DAG owner. `normal` priority becomes `medium`; blocked, failed and
cancelled entries retain their real state in the label rather than being shown as
successful completion. Each execution of a sub-agent, with or without a task, is a
separate standard tool row from the real `agent.create` call, built from the
runtime snapshot stream without polling and followed by the session's incarnation,
not by the prompt, until its final state. The plan alone shows the attempts of a
graph. The streams and their projections are ephemeral; a close, a replacement, and
a shutdown cancel and drain the observers. Admission fences reject late producers;
accepted buffered output still drains during close, unless a replacement prompt or
session owns the wire identity. Runtime execution revisions identify
actual turns independently of historical output revisions; terminal rows are not
reopened. These revisions and projections are not persisted. Validation remains
a task state, not an inference from standby.

`OperationFileChangeRecorder` is a neutral, task-local, non-Codable ToolCore
contract. LocalToolsSupport captures bytes at the local mutation's commit boundary
and carries them through the offloaded I/O closure into the non-Codable
`DirectAgentToolResult`; no provider wire or saved-session DTO changes. Text write,
edit, replace, multi-edit, append, patch, delete and move use a shared synchronous
mutation critical section. Patch evidence is published only after all commits
succeed, never from parsed hunk text or after a successful rollback. Move evidence
is a source deletion plus destination write. Missing old files use null old text;
binary/unreadable content and directories have explanatory text instead of a
fabricated diff. Text summaries accompany actual operation evidence; ordinary tool
results use standard `content` without a duplicate in `_meta`. ACP tool-call completions
also mirror every recorded changed path in standard `locations`, allowing clients to
expose each file artifact from a multi-file operation.

Capture runs only with an installed operation recorder and verifies regular-file
identity on the opened descriptor. Each text is limited to 64 KiB; snapshot reads
reserve a cumulative 256 KiB budget before reading, and emitted old/new texts share
a separate 256 KiB operation budget. Oversize, binary, special-file, or uncertain
evidence produces explanatory fallback, never a truncated diff.

Opaque foreground operations conservatively invalidate overlapping local evidence.
A launched `local.exec` background operation invalidates certainty for the rest of
that process: the return of its tool call is not proof that its writers stopped.
External processes not launched through this executor cannot be synchronized by
this in-process mechanism. Shell/Git/MCP effects themselves have text fallback,
not inferred per-operation patches. See `Docs/xcode.md` for host-rendering limits.

### Client-managed text files

When `initialize.clientCapabilities.fs` advertises boolean `readTextFile` and/or
`writeTextFile`, ACP injects a transient `ClientTextFileSystem` from ToolCore into
the prompt task. Child tasks inherit the root session's access and epoch fence;
for a client that reads child sessions, the request of a delegated agent names its
own; no ACP types enter the neutral runtime and no new model, feature-process or
persisted DTO is introduced. DirectToolExecutor still enforces the existing tool
grants. Read capability routes `local.read` and `local.multiRead`; write
capability routes `local.write`; both are required to route `local.edit`,
`local.multiEdit` and `local.replace`. Their model-visible descriptions identify
them as client-editor tools. Unsupported operations retain the existing local
implementation; an RPC error never retries the same operation on disk. Directory
creation for client writes is delegated to the client. Other operations, including
append, applyPatch, move and delete, are not filesystem ACP operations.

ACP serializes its own client writes per absolute path, rereads a known preimage
before writing, and verifies the acknowledged text by rereading it. These are
client-observed comparisons, not the local commit-boundary evidence described
above: ACP v1 has no compare-and-swap or revision token, so external editor
changes cannot be excluded atomically. A read failure never implies file absence.
Only complete known preimages and matching postimages can become standard diff
content, subject to the existing 64 KiB/text and 256 KiB/emitted-operation budgets,
binary checks and opaque-operation uncertainty. A successful write with unknown
or unverifiable content stays successful with explanatory fallback. Timeouts,
cancellation and expired sessions never enable local fallback; a sent write may
already have taken effect. Transport shutdown releases outstanding requests.

## Selective undo and review evidence

The undo history is runtime-only, and undo never runs Git.
`ChatSessionController` keeps it as `TurnFileChangeUndoHistory`
(`Sources/ZenCODERuntime/FileChanges/TurnFileChangeUndoHistory.swift`), bound to
the session ID: each finished turn keeps its summary entries with their exact
before and after images, the final image of each file, and the operations of its
tool calls with the agent, task, and task-graph identity. It holds the last 20
turns and about 32 MiB of evidence, always keeping the newest turn.
`resetFileArtifactState()` replaces it at a new, loaded, or restored session,
even one that reuses the session ID.

A selection is planned from this history alone (`ChatSessionController+FileUndo.swift`)
and then checked on disk (`TurnFileChangeUndoFileSystem.swift`): each file must be
a regular file or absent, inside the working directory, reached without a
symbolic link and outside `.git`, and hold exactly the image the newest reverted
change left. The check runs when the selection is planned, again when the undo is
applied, and once more right before each write. A file whose selected changes do
not chain exactly, with nothing untracked between them, or that changed in a
later turn, refuses the selection. A task selection also refuses a task ID bound
to several graphs and changes shared with another agent, and leaves out, without
touching them, changes without operation evidence. Writes are not a
transaction: a failure stops the undo, keeps what was restored, and reports the
restored and kept paths. A removed file is recreated with mode `0600`, since its
mode is not tracked; a restored file keeps its current mode.

`/undo`, `/undo file <path>`, `/undo turn <n>`, and `/undo task <id>` all go
through `ChatSessionController.undoFileChanges(_:)`: the selection is planned,
checked, and applied at once. A task undo that was applied also reports the plan's
`unattributedPaths`, the changes it left out, in a second `fileChangesNotUndone`
notice after `fileChangesReverted`. After an applied undo, `lastFileChangeSummary`
becomes the residue of the last turn, which `/changes` and `/review` read. ACP
answers `/undo` itself, with the same text and no patch.

The review prompt builds its tracked-change section with
`PlanningCommandKernel.reviewChangeSummarySection(_:focus:)`
(`Sources/ZenCODERuntime/Agent/Core/Commands/Prompts/ReviewPrompts.swift`): patches
of at most 12 KiB per file and 48 KiB in total, cut at whole lines, with the files
the focus names first. The terminal and the shared controller use it, and ACP
builds its `/review` prompt on the same section, falling back to the current
workspace changes when the session has no tracked summary. The rules treat
validation output as evidence only when it was observed as tool output in the
session, and reports, plan claims, and recollections as claims to verify.

## Terminal primary-screen ownership

During interactive chat, `TerminalPrimaryScreen` owns only the reserved tail
(prompt/status plus a dedicated modal area), not a replayable transcript.
`TerminalOutputSynchronization` serializes native transcript appends, owned-tail
receipts and surface commits. A receipt is returned inside its write transaction;
later output or removals, the append-only fallback and a change of columns
invalidate its removal rights. A resize that keeps the columns does not: the
terminal does not reflow the text, so after a successful CPR the owned rows are
still the ones just above the insertion row. While such a resize is pending,
output and removals wait in one ordered queue and receipts stay valid; a queued
removal is skipped, and the text after it appended below, when the columns it
was counted for, the reachable rows or a line boundary no longer match. The
fallback and stop write only the queued text.
An append scrolls inside the margins and cannot touch the tail, so it writes the
footer and the modal again only when they differ from what the screen last drew
(`shownSurfaces`); every other commit always draws them. The status spinner
commits the footer every 120 ms during a turn, which also repairs a screen
cleared from outside.

The real cursor is parked at column one of the chrome start between writes.
After physical reflow, only a successful CPR can authorize `J0` from that anchor.
`TerminalRawInput` remains the sole input reader; `TerminalCursorReport` separates
protocol replies from keys/paste and defers ordinary input during the handshake.
A query is refused if an input prefix is already buffered, without discarding or
splitting a possible paste delimiter. A reply is awaited for 2.5 s. A query
superseded by another physical resize does not trigger the fallback: geometry
commits are still recorded but write nothing, its reply is read and discarded,
and then exactly one new query is issued for the committed geometry, at once if
that geometry is already committed, otherwise at the next commit. At most one
query is outstanding, and a new one never precedes the read of the previous
reply. Timeout/cancellation quarantines only the already-started report prefix
for a bounded 750 ms grace period; new Escape keys retain ordinary polling
semantics. Callbacks never execute under the mux lock. No output transaction
waits for an input read, and input callbacks acquire output only after leaving
the raw-byte lock. Snapshot/output queues are transient and never persisted. A
failed/ambiguous handshake (timeout, rejection, cancellation, an invalid
position or a refused query), superseded or not, cancels modal results,
preserves the editor draft and latches append-only presentation without a fixed
footer. The fallback resets origin mode/margins and uses an emulator-clamped
bottom CUP plus CRLF, not cached geometry, so a taller physical terminal cannot
expose transcript to stale-coordinate writes. Stop and session preparation
drain queued output once, in order, without erasure when resize invalidates
ownership, including the debounce interval before a query exists.

The one full-screen modal (the `/subagent`, `/artifacts` and `/tools logs`
panels, `TerminalPrimaryScreen.beginFullScreenModal()`) is drawn on the
alternate screen instead of the modal area. A chrome as tall as the screen does
not survive reflow: the terminal pushes the parked row into the scrollback and
moves the cursor (Terminal.app puts it at the end of the content, at any
column), so no CPR marks the chrome start any more. The alternate screen is
entered only from an anchored main screen whose footer is hidden, so nothing
lies below the parked cursor it saves. While it is up no query is issued,
transcript appends are queued, a resize does not defer input, and a geometry
commit draws the whole frame again. Any other update writes only the rows that
differ from those on the alternate screen, after scrolling into place, inside
temporary margins, the ones that only moved
(`TerminalPrimaryScreen+AlternateDiff.swift`): a terminal without synchronized
output would flicker on rows erased and drawn again. Ending the modal leaves the
alternate screen: after a resize the main screen is anchored with one CPR before
the queued output is written; otherwise its margins and surfaces are written
again at once. Append-only fallback, stop, and signal restoration leave the
alternate screen first.

Standalone menus retain their pre-existing alternate-screen lifecycle. The
protocol and its remaining limits are recorded in
[terminal-cpr-validation.md](terminal-cpr-validation.md); a synthetic VT model
is not evidence that a real terminal's native history/reflow behavior has passed.
