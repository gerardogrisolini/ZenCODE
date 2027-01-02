# Embedding ZenCODECore in a Host App

This guide is for an app that drives ZenCODE chat sessions through the
`ZenCODECore` library, for example the macOS app, which lives in this
repository as the standalone package `Sources/ZenApp`: it depends on the root
package by path (`path: "../.."`), and the `macos` CI job builds it. A
host outside this repository depends on a release tag instead (see
[Dependency](#dependency)). The app is one more channel of the shared chat
session, next to the terminal, ACP, and the headless runner (see the shared
chat session controller under
[Compatibility Contract](architecture.md#compatibility-contract)).

Every symbol used here is public. The examples use the same composition path
as `Tests/ZenCODECoreTests/Chat/ChatPublicAPITests.swift` (the view model is in
`ChatPublicAPITestSupport.swift` next to it), which compiles it without
`@testable`.

## Dependency

The Chat API is public from version 4.0.0. Release tags follow the `vX.Y.Z`
contract of [release.md](release.md).

```swift
// Package.swift of the app
.package(url: "https://github.com/gerardogrisolini/ZenCODE.git", from: "12.0.0"),
// in the target
.product(name: "ZenCODECore", package: "ZenCODE"),
```

The package uses Swift tools 6.4 and requires macOS 26.

The examples describe the API of 12.0.0. `from:` never resolves the next major
version, so a host moves to a new major release by raising this floor:
[Migrating to 13.0.0](#migrating-to-1300) describes what changed after 12.x,
[Migrating to 12.0.0](#migrating-to-1200) what changed after 7.x, and
[Migrating to 7.0.0](#migrating-to-700) what changed before.
A host that followed `from: "6.0.0"` met removals in 6.1.0, which removed the
unused public Chat API as an announced exception (see "Announced migration:
unused Chat API" under [Compatibility Contract](architecture.md#compatibility-contract)),
and in 6.1.1 and 6.1.2, which removed public symbols of `ZenCODECore` outside
Chat. The semantic versioning
promised by the Compatibility Contract covers only the public API of
`Sources/ZenCODERuntime/Chat`. The guide also uses symbols outside it,
for example `AppStorageDirectory`, `AgentConfiguration`, `AgentProfileStore`,
and `AgentSettingsModelManifest`: the contract does not version them, and
removals of such symbols are listed in the [CHANGELOG](../CHANGELOG.md) as
**Breaking** entries.

Two library products expose the runtime. `ZenCODECore` is the complete one: the
terminal UI, the interactive setup, ACP, and the CLI launcher, and it
re-exports `ZenCODERuntime`, so `import ZenCODECore` sees the whole public API
of the runtime. `ZenCODERuntime` is only the shared runtime, for an integrator
that needs none of those. It is available since 6.2.0 (see the
[CHANGELOG](../CHANGELOG.md)) as
`.product(name: "ZenCODERuntime", package: "ZenCODE")`. The macOS app still
imports `ZenCODECore`, because it uses public helpers of the terminal UI:
`TerminalSubAgentSnapshotMailbox` (with `TerminalSubAgentLifecycle` and
`TerminalSubAgentReloadKey`), `TerminalGitStatusSummary`,
`ToolMutationClassifier`, and static helpers of `TerminalChat`. See
[Target Layout](architecture.md#target-layout).

## Composition

Compose a session in this order. Before all of it, the `main` of a program whose
sessions run `local.exec` makes the program the helper of its sandboxed commands
(see [Command Sandbox](#command-sandbox)).

1. Set the support directory with
   `AppStorageDirectory.configureSupportDirectoryURL(_:)` before anything
   reads the settings. Without it the core uses `~/.zencode` in the real home
   folder instead of the sandbox container. Tests use the task-scoped
   `AppStorageDirectory.withSupportDirectoryURL(_:operation:)` instead.
2. Build an `AgentConfiguration`. A hosted configuration,
   `AgentConfiguration(hostedModelID:availableAgents:availableModels:workingDirectory:appMode:)`,
   carries the app's models and agent profiles as `hostedModels` and
   `hostedAgentProfiles`. A configuration from arguments,
   `AgentConfiguration(arguments:appModeOverride:)`, reads the models and
   agents that setup saved in the support directory.
3. Build the `ChatSessionEnvironment` from the configuration.
4. Build the `ChatSessionHost`, the container of the chat sessions of the
   process, over the session runner
   (`ChatSessionHost(runner:environment:sleepAssertionReason:)`, with the
   runner from `ChatSessionRuntimeFactory.makeSessionRunner(...)`, the
   low-level construction point of the runtime). One host per process: it
   owns the runner, the Telegram router and poller the Telegram channel of
   every slot shares (two hosts on one bot would run two long polls, which
   Telegram refuses with HTTP 409), the sleep assertion, and the epochs of
   every session.
5. Open a *slot* for each place the app runs sessions in (a window) with a
   `ChatSlotDescriptor`: the host, the consent authorizer, the presenter, the
   hooks, and the commands of the window, which the slot keeps across its
   sessions. Then start its session with `newSession(in:sessionID:)`, which
   returns the *incarnation*: the session id, the controller, and its epoch.

```swift
import Foundation
import ZenCODECore

@ChatSessionActor
func makeSession(
    supportDirectoryURL: URL,
    workspaceURL: URL,
    modelID: String,
    models: [AgentSettingsModelManifest]
) async throws -> AppSession {
    AppStorageDirectory.configureSupportDirectoryURL(supportDirectoryURL)

    let configuration = try AgentConfiguration(
        hostedModelID: modelID,
        availableAgents: AgentProfileStore.defaultProfiles(),
        availableModels: models,
        workingDirectory: workspaceURL,
        appMode: true
    )
    let environment = ChatSessionEnvironment(
        configuration: configuration,
        featureRuntime: nil,
        userHomeDirectoryURL: nil
    )

    let presenter = AppPresenter()
    let host = AppInteractionHost()
    let authorizer = ChatToolConsentAuthorizer(host: host)
    let runner = ChatSessionRuntimeFactory.makeSessionRunner(
        toolAuthorizationHandler: { await authorizer.authorize($0) }
    )
    let sessionHost = ChatSessionHost(
        runner: runner,
        environment: environment,
        sleepAssertionReason: "My app chat session active"
    )
    let hooks = AppChannelHooks()
    let slotID = try sessionHost.openSlot(ChatSlotDescriptor(
        identity: .window("main"),
        workingDirectory: workspaceURL,
        presenter: presenter,
        interaction: .host(host),
        authorizer: authorizer,
        channelHooks: hooks,
        publishesState: false
    ))
    let incarnation = try await sessionHost.newSession(
        in: slotID,
        sessionID: UUID().uuidString.lowercased()
    )

    let session = AppSession(
        sessionHost: sessionHost,
        incarnation: incarnation,
        presenter: presenter,
        hooks: hooks
    )
    try await session.start()
    return session
}
```

`makeSessionRunner` uses `ChatSessionRuntimeFactory.productionBackendFactory`
unless the app passes another `backendFactory`. That property is the one place
of the runtime (`ZenCODERuntime`) that chooses a backend; the app, like `zen`,
is a composition root that injects it. Its `sessionToolHost` (`nil` by default)
adds the [session tools](#session-tools); a slot can bring its own. A
`ChatSessionController` can still be built by hand with
`ChatSessionController(sessionID:managementRuntime:environment:workingDirectory:presenter:host:authorizer:)`
over the same runner, as the headless runner does: such a controller runs on
its own, outside any slot, and switches session in place.

The host runs one incarnation per slot. `/sessions new`, a saved session
loaded or restored from a checkpoint, `newSession(in:sessionID:)`, and
`loadSavedSession(in:name:checkpointEntryID:)` replace it: the previous
controller is fenced, its pending requests refused, and a new controller
starts from the defaults a launch in the slot's folder would start from (a
loaded session restores the selection saved with it), with the slot's
presenter, host, hooks, and commands; selection, plan, workflow, and
transcript never carry over. The agent of those defaults is
`ChatSessionEnvironment.startingAgent(forWorkingDirectory:)` for the slot's
`workingDirectory`: the launch agent (`launchAgent`) when the folder is the
launch folder (`launchWorkingDirectory`), without reading anything; in another
folder, the default developer of that folder's project, among the hosted
profiles or the configured ones; and the launch agent in every folder when the
launch requested one (`requestedAgentName`: `--agent`, `ZENCODE_AGENT`, the
hosted `agentName`) or when the profiles cannot be read. The model follows that
agent, with the launch model as the last fallback, unless the launch gave an
explicit model. A slot opened with
`ChatSlotDescriptor.keepsSelectionOnNewSession` set to `true` is the
exception for the selection: every new session (`/sessions new`,
`newSession(in:sessionID:)`) starts from the selection of the session it
replaces (agent, model, thinking level, tools, and skills) instead of those
defaults; a load still restores the selection saved with the session,
and the first session of the slot and the one after `closeSession(in:)`
start from the defaults of the slot's folder. The option is `false` by default; the
terminal, `zen --telegram`, and the macOS app set it for their slots. Every
session the macOS app opens, the first of a window and each New Session, is a
first session of a slot of its own, so it starts from those defaults and never
copies the selection of another session. Loading a
saved session whose ID is already running or being loaded in another slot is
refused before replacing the requesting slot's conversation.

By default every slot runs on the host's `runner`, which has one model backend,
so a model or agent change in one slot can interrupt the turns of the others. A
slot that changes its model, agent, thinking level, tools, or skills while the
other slots work sets `ChatSlotDescriptor.usesDedicatedRunner` to `true`
(`false` by default, always `true` with a `sessionToolHost`): `openSlot(_:)`
then creates a runner of its own for the slot, a sibling of the host's. The
sibling shares the tool authorization handler, the MCP runtime with its
connected servers, the feature runtime, the backend factory, the task-graph
store, and the memory registry, and has its own backend, sessions,
authorization router, shared chat, and task orchestrator. `runner(in:)` returns
the runner a slot runs on (`nil` for a slot that is not open): use it instead
of `runner` for the runner-level calls of the slot's sessions, such as
`subAgentSnapshotEvents(rootSessionID:)`. A dedicated runner starts in the
standard access mode, so an app that starts a slot in another mode sets it on
that slot's runner with `setLocalExecAccessMode(_:)`. `closeSlot(_:)` shuts the
dedicated runner down without disconnecting the shared MCP servers, and
`shutdown()` shuts every dedicated runner down before the host's.

With the user's configured models, `/models` and `/think` save the choice as
the default of the settings. A host whose sessions keep their own choices side
by side, like the sessions of the macOS app, builds its environment with
`persistsModelSelections: false` (`true` by default): the two commands then
change only the session, and new sessions still start from the saved defaults.
With hosted models nothing is ever saved.

Follow the slot with `incarnations(in:)`, which
yields the current incarnation at once and then each new one, or read it with
`incarnation(in:)`. `closeSession(in:)` ends a slot's session, `closeSlot(_:)`
ends the slot, and `shutdown()` ends every slot and the runners.

## Process Settings

`diagnosticLogLevel` and `usageStatisticsEnabled` in `settings.json` switch the
diagnostic log and the [usage statistics](zen.md#usage-statistics) of the whole
process, both off by default. `zen` and the macOS app apply them at startup; the
runtime factories do not. A host that uses neither calls, once, after
`AppStorageDirectory.configureSupportDirectoryURL(_:)` and before it builds the
first session runner, `AgentRuntimeSettingsApplication.applyPersistedSettings()`;
the process does not observe `settings.json` afterwards. To choose the values
itself it calls `ZenLogger.configure(_:)` and
`UsageStatisticsRecorder.shared.setEnabled(_:)`. `ZENCODE_LOG` is ignored.

## Saved API Keys and Sign-ins

Where the system has a secret store, the API keys and sign-ins of
`settings.json` are not in the file (see
[Saved API Keys and Sign-ins](zen.md#saved-api-keys-and-sign-ins) in the guide).
`AgentSettingsManifestStore` joins the two, so a host reads and saves the
manifest as before.

A host that uses the saved settings calls this once, after
`AppStorageDirectory.configureSupportDirectoryURL(_:)`, before it reads them, and
off the main actor:

```swift
try AgentSettingsManifestStore.prepareSecrets(operatorIsPresent: true)
```

- It moves the secrets that are still in the file to the store.
- With `operatorIsPresent: true` the system may open a window, for example to ask
  for the keychain password, and the call waits for the answer. With `false` it
  throws instead.
- It does not report a missing or invalid `settings.json`. When only the move
  fails, `warningSink` gets the reason (standard error by default) and the file
  keeps the secrets; the next start or save tries again.

While the store holds nothing and does not take secrets that were never moved,
saves keep them in `settings.json`, with one visible warning per process. Once
they have moved, they never go to the file again.

Secrets that cannot be used throw `AgentSettingsSecretsError`, never an
`AgentSettingsManifestStoreError`:

| Case | Meaning |
| --- | --- |
| `unavailable` | The store does not give them now, or not to this program, or fails without saying that they are lost. |
| `unreadable` | Nobody can read them any more; `zen --setup` offers to start over. |
| `undecryptable` | Linux: the key of the system is missing, or the security chip refuses, as after a change of Secure Boot. Putting that back makes them readable again; `zen --setup` says how, and offers to start over. |
| `notSaved` | The store did not take them; nothing was changed. |

The configuration exists in all four cases, so do not treat them as "not
configured". `AgentSettingsManifestStore.load()` returns `nil` for them as for a
missing file: use `loadRequired()` to tell them apart.

On macOS the keychain item trusts the program that saved it. A host is another
program than `zen`, so macOS asks the user before the host reads the item that
`zen` saved, and the reverse. Sign the host with a stable identity, or macOS asks
again after every build. The tool results of a host's runners also have the saved
secrets, and the keys and tokens that ZenCODE takes from the environment,
replaced by `[redacted by ZenCODE]` (see
[security.md](security.md#secrets-in-tool-results)). A test process never uses
the store.

## Isolation

`ChatSessionHost` and `ChatSessionController` are isolated to the
`ChatSessionActor` global actor. Their initializers are `nonisolated`, so the
app creates them from any context. From the main actor or a nonisolated
context, every other call to the host or the controller takes `await`. The
`TelegramChannel` and the protocol `ChatSessionChannelHooks` are isolated to
`ChatSessionActor` too. Open the slots inside a `@ChatSessionActor` context.

`ChatSessionPresenter` and `ChatInteractionHost` are `Sendable` protocols with
`async` requirements, so their implementations can live on the main actor.

Every session and every observer of the app share the single
`ChatSessionActor` executor, and the controller awaits each observer
(`ChatSessionObserver`, see [Observing a Session](#observing-a-session))
before the presenter of the channel that drives the slot. A presenter that
blocks therefore delays every session: return quickly from each call, for
example by enqueuing the output and rendering it elsewhere.

### Presenter

The controller calls the presenter in event order and awaits each call.
Every requirement has a no-op default: implement only what the app renders.

```swift
@MainActor
final class AppPresenter: ChatSessionPresenter {
    private(set) var assistantContent: [String] = []
    private(set) var notices: [String] = []

    func presentAssistantContent(_ content: String) async {
        assistantContent.append(content)
    }

    func presentSessionNotice(_ notice: ChatSessionNotice) async {
        notices.append(ChatSessionNoticeText.text(for: notice))
    }
}
```

`ChatSessionNoticeText.text(for:)` is the text the terminal writes for a
notice. An app that renders notices its own way switches over
`ChatSessionNotice` with a `default` case.

A live voice turn (see [Live voice](#live-voice)) reaches the presenter as a
typed turn does: `turnWillStart(_:)` with a `ChatTurnRequest` whose `isLiveVoice`
is `true`, the transcript and the tool calls, `presentFileChangeSummary(_:)`,
and `turnWillFinish()`. A typed turn hands the plan it completed and its
file-change summary to the channel in its `ChatTurnResult`
(`automaticallyCompletedPlan` and `fileChangeSummary`), which a voice turn does
not have, so the presenter has two more requirements, each with an empty
default: `presentLiveVoiceCompletedPlan(_:)`, once, before
`presentFinalResponse(_:)`, and `presentLiveVoiceFileChangeSummary(_:)`, right
after `presentFileChangeSummary(_:)` with the same summary. A presenter that
renders `presentFileChangeSummary(_:)` (or the reducer's
`fileChanges.turnSummary`) shows the summary of a voice turn without them. A
presenter that writes the summary from `ChatTurnResult.fileChangeSummary`, and
so renders no `presentFileChangeSummary(_:)`, which would write the summary of a
typed turn twice, implements `presentLiveVoiceFileChangeSummary(_:)` to write
the summary of a voice turn, and `presentLiveVoiceCompletedPlan(_:)` for its
plan.

### Host

The host declares what it can do in `capabilities`. `requestToolConsent(_:)`
is the only requirement without a default. The controller asks for a menu,
a text line, an external open, or an attachment only when the matching
capability is declared (`.singleChoice`, `.multipleChoice`,
`.focusedMultipleChoice`, `.textInput`, `.externalOpen`,
`.attachmentPicker`); otherwise a `choose…` operation returns the
non-interactive output of its command. A `nil` answer is a refusal.

```swift
@MainActor
final class AppInteractionHost: ChatInteractionHost {
    nonisolated let capabilities: ChatChannelCapabilities = []

    func requestToolConsent(_ request: AgentToolAuthorizationRequest) async -> ChatConsentDecision? {
        nil
    }
}
```

To show the command of a consent request, `ChatConsentCommandLine(request:)`
gives it on one line, sanitized as on the terminal card, split into runs whose
`isExecutable` marks every occurrence of every executable the consent covers
(for `local.exec` the identities the consent remembers, for another tool its
first word), so the host can emphasize them as the terminal and the macOS app
do. A shell command that is approved as a whole has its executables marked too
when they are all known, otherwise nothing. `ChatConsentText` gives the texts
that the terminal card and the macOS app's consent sheet write the same way: the
one-line scope of "Always" (`alwaysScopeText(for:)`, which tells the executables
from the exact request; `alwaysScopeText(forToolName:)` knows only the tool) and
an untrusted request field as one sanitized line (`oneLine(_:)`).

### Channel hooks

`ChatSessionChannelHooks` are the app's own steps between the steps of an
operation. Every requirement has a default. The slot and the controllers hold
the hooks weakly, so the app keeps them.

The steps of a session that changes are one hook,
`incarnationDidChange(reason:)`, whose `ChatIncarnationChange` names the step
and carries what it hands the channel: `.newSessionWillStart` and
`.newSessionDidStart` around `/sessions new`; `.savedSessionWillLoad`,
`.savedSessionWillRestore`, and
`.savedSessionDidRestore(transcript:contextWindow:)` of the load of a saved
session, the last one where a channel replays the restored conversation; and
`.sessionDidCompact(contextWindow:)` after `/sessions compact`. The first step
of `/sessions new` and of a load runs on the controller being replaced, the
later ones on the new controller. The other hooks are the steps of a selection
that creates the session again (`agentDidChange(_:)`,
`sessionWillCreate(reason:)`, `sessionDidCreate(reason:)`,
`modelPreloadDidEmit(_:)`, and `modelDidPreload(_:reason:)`, with a
`ChatSessionRecreationReason`) and of a selection command
(`selectionDidApply(_:command:)`, with a `ChatSelectionCommand`), the values
the channel knows (`responseLanguageSection()` and `commandContextWindow()`),
the lock of the response language before the turn of an approved plan
(`responseLanguageShouldLock()`), and the composition and environment of a turn
the slot's Telegram channel runs (`turnSessionConfiguration(for:controller:)`,
`turnsIncludeActivePlanProgress`, and
`runTurnFromAnotherChannel(controller:_:)`, see
[Telegram Channel](#telegram-channel)).

```swift
@ChatSessionActor
final class AppChannelHooks: ChatSessionChannelHooks {
    weak var session: AppSession?

    func incarnationDidChange(reason: ChatIncarnationChange) async {
        switch reason {
        case .newSessionDidStart, .savedSessionDidRestore:
            await session?.sessionDidChange()
        default:
            break
        }
    }
}
```

`responseLanguageSection()` is the response-language section of the system
prompt that a selection operation composes; the app returns the same value it
passes as `responseLanguageSection` to a turn. The controller also copies it
into `AgentCoreSessionConfiguration.responseLanguageSection`, from which the
agents the session delegates get the same section in their own system prompt;
an app that builds its configurations without the controller sets that field
itself, or its delegated agents keep the generic rule. The id of the session
`/sessions new` starts is the slot's: its `ChatSlotDescriptor.sessionIDPrefix`
(`ChatSlotDescriptor.defaultSessionIDPrefix`, `chat`, unless the app names
another), a dash, and a new lowercased UUID.

### Session

The session object of the app owns the hooks and follows its slot in the
host: `controller` is the controller of the slot's current incarnation. It is
isolated to `ChatSessionActor`, so it reaches the host and the controller
without hopping. The slot's Telegram channel belongs to the host (see
[Telegram Channel](#telegram-channel)); the app never owns it.

```swift
@ChatSessionActor
final class AppSession {
    let sessionHost: ChatSessionHost
    let slotID: ChatSlotID
    /// The controller of the slot's current incarnation: a new one after
    /// `/sessions new` or a loaded session.
    private(set) var controller: ChatSessionController
    private(set) var epoch: UInt64
    private let presenter: AppPresenter
    private let hooks: AppChannelHooks
    private var incarnationObservation: Task<Void, Never>?

    init(
        sessionHost: ChatSessionHost,
        incarnation: ChatSessionIncarnation,
        presenter: AppPresenter,
        hooks: AppChannelHooks
    ) {
        self.sessionHost = sessionHost
        slotID = incarnation.slotID
        controller = incarnation.controller
        epoch = incarnation.epoch
        self.presenter = presenter
        self.hooks = hooks
        hooks.session = self
    }

    /// Once, before the first turn: the launch agent's tools and skills,
    /// the task-graph observer, then the slot's next incarnations.
    func start() async throws {
        await controller.applyInitialAgentSelectionIfNeeded()
        try controller.applyInitialSkillSelectionIfNeeded()
        await controller.startTaskGraphObserver()
        let incarnations = sessionHost.incarnations(in: slotID)
        incarnationObservation = Task { [weak self] in
            for await incarnation in incarnations {
                guard let incarnation, let self, incarnation.epoch != self.epoch else { continue }
                self.controller = incarnation.controller
                self.epoch = incarnation.epoch
            }
        }
    }

    /// After a new or loaded session: observe its task graph, and move the
    /// Telegram topic to it (nothing happens without a topic).
    func sessionDidChange() async {
        await controller.startTaskGraphObserver()
        await sessionHost.telegramChannel(in: slotID)?.rebind(
            sessionID: controller.sessionID,
            displayName: controller.savedSessionState.savedSessionName ?? controller.sessionID
        )
    }

    /// Closing the slot shuts its Telegram channel down with it.
    func close() async {
        incarnationObservation?.cancel()
        await controller.stopTaskGraphObserver()
        await sessionHost.closeSlot(slotID)
    }
}
```

`applyInitialAgentSelectionIfNeeded()` applies the launch agent's profile, so
call it once per incarnation: a second call resets the tool and skill
selection to the profile. `.newSessionDidStart` and `.savedSessionDidRestore`
reach the hooks on the new controller, after the host replaced the
incarnation, so `controller` is already the new one there. When the last
window closes, `sessionHost.shutdown()` ends every slot and the runners.

## Running a Line

A line goes through the controller in this order:

1. `admitLine(_:in:dormantCommands:)` on the host, which tells whether the app
   may run the line now: while Telegram drives the slot the app is dormant and
   runs only the lines that take the slot back, `/telegram` and `/telegram
   off` (always admitted), plus the commands of its own that the app keeps,
   which it names as a `ChatSlotAdmission.DormantCommands` option set: `.exit`
   admits `/exit`, for an app that closes its window with it, and `.browsing`
   admits `/artifacts` and `/memory` (with any argument), which only browse
   what the session holds. The default is `.exit`, so a host that passes
   nothing runs `/telegram`, `/telegram off`, and `/exit`, as it always did; an
   app that offers the browsing commands should pass `[.exit, .browsing]`, as
   the terminal and ZenApp do, and a channel with no such command passes `[]`,
   as ACP does, so that a line it would send to the model as a prompt (`/exit`
   is one) is refused instead. An admitted line is
   `ChatSlotAdmission.admitted`; every other line gets
   `.refused(ChatSlotAdmission.dormantRefusalText)`, which the app shows
   instead of running it;
2. `handleCommandLine(_:context:)` for a slash command;
3. `pendingReplyAction(for:)` for any other line, so a reply the session is
   waiting for (the goal of `/plan approve`, a Planner question, a `/goal`
   workflow) is not sent as a new prompt; `nil` means the line is a prompt;
4. `reservePrompt(in:)` on the host, which reserves the right to run one
   prompt on the slot's current incarnation in the same step as it checks
   that none runs (`ChatSessionHostError.sessionBusy` otherwise);
5. `turnSessionConfiguration(for:responseLanguageSection:)`, the
   configuration of one turn with its purpose, composed as the terminal
   composes it;
6. `runTurn(_:)` with a `ChatTurnRequest` (`includesActivePlanProgress: true`
   sends the plan progress, as the terminal does), then `releasePrompt(_:)`.

```swift
extension AppSession {
    func submit(_ line: String) async throws {
        var prompt = line
        var purpose = ChatTurnPurpose.normal
        var typedByOperator = true

        if case let .refused(text) = sessionHost.admitLine(
            line, in: slotID, dormantCommands: [.exit, .browsing]
        ) {
            presenter.show(text)
            return
        }
        let outcome: ChatCommandOutcome?
        if line.trimmingCharacters(in: .whitespaces).hasPrefix("/") {
            outcome = await controller.handleCommandLine(line, context: [])
        } else {
            outcome = await controller.pendingReplyAction(for: line)
        }
        if let outcome {
            for notice in outcome.notices {
                await presenter.presentSessionNotice(notice)
            }
            switch outcome.action {
            case let .startTurn(commandPrompt, commandPurpose, locksResponseLanguage):
                prompt = commandPrompt
                purpose = commandPurpose
                typedByOperator = locksResponseLanguage
            default:
                // `.none`: the command is complete. `.channelCommand`: a
                // command the app runs itself, or one it does not offer.
                return
            }
        }

        // One prompt per incarnation; the reservation names the epoch it
        // runs under and is dropped with a cancel or a new session.
        let reservation = try sessionHost.reservePrompt(in: slotID)
        defer { sessionHost.releasePrompt(reservation) }
        let configuration = await controller.turnSessionConfiguration(
            for: purpose,
            responseLanguageSection: nil
        )
        let result = try await controller.runTurn(ChatTurnRequest(
            prompt: prompt,
            attachments: typedByOperator ? controller.consumePendingAttachments() : [],
            purpose: purpose,
            sessionConfiguration: configuration,
            includesActivePlanProgress: true,
            origin: .app
        ))
        presenter.showEnding(of: result)
    }

    /// Stops the prompt that runs: the controller's turn is fenced and the
    /// reservation dropped in one step, so the next prompt can be reserved
    /// at once; the task that awaits `runTurn(_:)` is then cancelled.
    func cancel(_ turnTask: Task<Void, Error>?) {
        sessionHost.cancelPrompt(in: slotID)
        turnTask?.cancel()
    }
}
```

Notes on the flow:

- What a command shows while it runs reaches the presenter as it happens; the
  outcome carries only the closing notices, which the channel presents.
- `ChatCommandAction.startTurn` carries the prompt and the purpose of the turn
  a command starts (`/plan`, `/goal`, `/review`, an approved plan).
  `locksResponseLanguage` is `true` for a prompt the operator typed, which
  takes the attachments staged by `/attach`, and `false` for a prompt the
  command built.
- `context` holds the facts that decide which commands the operator sees
  (`ChatCommandContext`).
- The plan progress is not part of the configuration: with
  `includesActivePlanProgress: true` the controller adds it to the turn
  instruction of normal and `/goal` turns, only when it changed. Without it (the
  default, as ACP and the headless runner) the turn sends none.
- Route live `@mentions` before `pendingReplyAction(for:)`:
  `SharedChatMentionParser.parse(from:)` reads them, and they are never a
  reply (see [Observing the Shared Chat](#observing-the-shared-chat) for
  sending them).
- Run one turn at a time, as the terminal and ACP do: `reservePrompt(in:)`
  refuses a second one with `.sessionBusy`, and so do `/sessions new` and a
  load while a prompt is reserved. A line that arrives while a turn runs
  either runs at once, when
  `controller.commandRegistry.isAvailableDuringGeneration(line)` is `true`,
  or waits in the app's queue (`ChatPromptQueue`) until the turn ends.
- To stop a turn, call `cancelPrompt(in:)` on the host, which fences the
  controller's turn (`cancelActiveTurn()`) and drops the reservation in one
  step, so the turn writes nothing back while it unwinds, then cancel the
  task that awaits `runTurn(_:)`. A failed or cancelled turn throws a
  `ChatTurnFailure`, which carries the file changes the turn still made.
  Work that suspended checks its reservation again before it writes
  (`holdsPrompt(_:)`, `withReservedIncarnation(_:_:)`); a replaced or closed
  incarnation never matches.
- The session operations and selections are controller methods too
  (`chooseModel()`, `selectModel(id:)`, `selectTools(keys:)`,
  `startNewSession(newSessionID:)`, `saveSession(…)`, `loadSavedSession(…)`,
  `compactSession(maxTokensOverride:)`, and the others); they return a
  `ChatSelectionOutcome` or a `ChatSessionOperationOutcome`. On a controller
  the host runs, `startNewSession(newSessionID:)` and `loadSavedSession(…)`
  replace the incarnation, as `newSession(in:sessionID:)` and
  `loadSavedSession(in:name:checkpointEntryID:)` of the host do.

## Overviews

The task-graph and sub-agent overviews reach the presenter as values
(`ChatTaskGraphOverview`, `ChatSubAgentOverview`); the text is the app's.

- `startTaskGraphObserver()` binds the observer to the current session, and
  `stopTaskGraphObserver()` stops it. Start it again after the session
  changes. The controller then calls
  `presentTaskGraphOverview(_:origin:publication:)`, debounced. Do not show an
  `.automatic` overview whose `isSignificant` is `false`; an `.explicit` one,
  from `/tasks`, is always shown. The `taskGraph` of a
  `ChatSessionStateReducer` snapshot follows the automatic overviews only: the
  explicit one reaches the presenter of the channel where the command runs
  and no one else.
- `publishSubAgentOverviewIfChanged(relatedToolName:presenter:)` publishes the
  sub-agent overview around an `agent.*` tool call. While a blocking `agent.*`
  call runs, `startSubAgentOverviewRefreshIfNeeded(presenter:)` refreshes it
  every 2 s, and `stopSubAgentOverviewRefresh(presenter:)` stops the refresh
  and publishes once. The terminal calls them from its presenter's
  `presentToolCallStarted` and `presentToolCallSettled`. The presenter
  receives `presentSubAgentOverview(_:origin:publication:)`.
- `reserveTaskGraphOverviewPublication()` and
  `reserveSubAgentOverviewPublication()` let the presenter drop a publication
  that a later one overtook. The default `nil` presents them as they come.

The app can also read the session's sub-agents itself, without a presenter.
Both reads are scoped to the controller's `sessionID`, the root session the
sub-agents of the session are registered under (the runner receives it as
`rootSessionID`):

- `AgentCoreSessionRunner.subAgentSnapshotEvents(rootSessionID:)` streams the
  snapshots of the session's sub-agents (`DirectSubAgentRuntime.AgentSnapshot`)
  now and after every change. While the runner has no backend yet (no turn ran
  and no model was preloaded), the stream finishes at once: subscribe again
  once a turn has started. The stream never finishes by itself, not even when
  the backend shuts down, so cancel the task that iterates it when the window
  closes or the session changes.
- `ChatSessionController.subAgentTranscript(agentID:)` returns the live
  conversation of one sub-agent as a `ChatSubAgentTranscript`
  (`ChatTurnEntry.Kind` values, oldest first): the agent's backend history at
  the time of the call, including a turn still running. Its `toolDurations`
  give the elapsed time of the agent's completed tool calls by tool call id,
  the time the Core's tool executor measured for each call
  (`DirectAgentToolResult.elapsed`), kept in memory (the last 512 calls of
  the agent; a running call, a call without an id, or a result without a
  time, has none): the rebuilt `kinds` carry no time of their own. The
  backend records a tool result before it reports the completion, and the
  Core records the duration when it handles that report, so a later read can
  add only a duration: compare `toolDurations` too, not only `kinds`, to know
  when to draw again. The read itself stores nothing. It is `nil` for an
  agent that does not belong to the session and for an agent whose backend
  was shut down
  (closed, cancelled, failed, or released from standby): the Core keeps no
  copy of the history, so an app that shows the conversation after the agent
  ends keeps its own last read.

The tool calls of the delegated sub-agents reach the presenter as
`presentSubAgentToolEvent(_:)` (a no-op by default), one call when a tool
call starts and one when it completes, on the presenter of the turn running
now (the slot's presenter outside a turn). The host routes them: before its
first hosted turn it makes its router the runner's handler of these events
(`AgentCoreSessionRunner.updateSubAgentToolEventHandler(_:)`), and the router
hands each event to the controller of every slot that runs the agent's root
session, oldest incarnation first
(`ChatSessionController.presentSubAgentToolEvent(_:)`). The controller does
the shared part: it captures the baseline of the files a started call
touches, presents a completed call's file changes as live artifacts of the
running turn, and publishes the sub-agent overview on the presenter it
presented the event on.

- The runner's handler belongs to the host: an app that runs its sessions in
  a `ChatSessionHost` must not replace it with
  `updateSubAgentToolEventHandler(_:)`, or the events no longer reach any
  slot. Render the events in the presenter instead.
- The delivery is sequential, and the sub-agent's work loop waits until the
  event is presented before it goes on: a slow `presentSubAgentToolEvent(_:)`
  slows the agent down. It does not deadlock it, but while a channel holds
  the slot's output (the terminal rendering what it catches up with after
  Telegram drove the session) the agent waits with it.

## Observing a Session

`ChatSessionStateReducer` is a presenter that keeps the observable state of a
session, so the app renders a value instead of keeping state of its own. It
records what the controller presents in one ordered log per session
(`ChatTurnEntry`, with a strictly increasing `sequence`) and publishes a
`ChatSessionSnapshot` after every change. The snapshot's `transcript`
(prompts and closed assistant blocks), `activity` (tool calls), `notices`, and
`fileChanges.artifactHistory` are projections of the `log`. The other members
are sub-states of their own: `turn` (phase, the text still streaming in
`liveAssistantText` and `liveThought`, metrics, context window, usage),
`taskGraph` (the latest automatic overview; see [Overviews](#overviews)),
`subAgents`, `fileChanges.turnSummary`, `selection`,
`savedSession`, `pendingRequests`, and `summary`. Assistant text reaches the
log in blocks, closed where the session transcript closes them. The log also
holds entries that no projection does: a `contextCompaction` entry records
that the runtime compacted the conversation by itself while a turn ran (the
`DirectAgentContextCompaction` payload counts messages and attachments removed
from the recent window, not how many are represented in the summary), and an
app that draws it reads it from the `log`. A client that switches over
`ChatTurnEntry.Kind` has a `default` case
for the kinds a minor release adds.

`ChatPendingRequestHost` is a host that publishes every interaction the
controller asks for (tool consent, menus, a text line, the choice of one or
more attachments (`pickAttachment(startingAt:)` and `pickAttachments(startingAt:)`,
answered with `.attachment(_:)` and `.attachments(_:)`), and workspace access
when `gatesWorkspaceAccess` is `true`) in the snapshot's
`pendingRequests`, and waits until the app answers it. A slot opened with
`publishesState: true` gives every incarnation a reducer, attached to the
controller before anything is presented, and a slot that asks with
`.pendingRequests(capabilities:gatesWorkspaceAccess:openExternal:)` gives
every incarnation a pending-request host bound to that reducer, which refuses
the requests still open when the incarnation ends:

```swift
struct ObservedSession: Sendable {
    let sessionHost: ChatSessionHost
    let slotID: ChatSlotID
    let controller: ChatSessionController
    let reducer: ChatSessionStateReducer
    let host: ChatPendingRequestHost
}

@ChatSessionActor
func makeObservedSession(
    environment: ChatSessionEnvironment,
    workspaceURL: URL
) async throws -> ObservedSession {
    let runner = ChatSessionRuntimeFactory.makeSessionRunner(toolAuthorizationHandler: nil)
    let sessionHost = ChatSessionHost(runner: runner, environment: environment)
    let slotID = try sessionHost.openSlot(ChatSlotDescriptor(
        identity: .window("main"),
        workingDirectory: workspaceURL,
        presenter: AppPresenter(),
        interaction: .pendingRequests(
            capabilities: [.toolConsent, .singleChoice, .multipleChoice, .textInput],
            gatesWorkspaceAccess: true
        ),
        authorizer: ChatToolConsentAuthorizer(host: AppInteractionHost()),
        defaultOrigin: .app,
        publishesState: true
    ))
    let incarnation = try await sessionHost.newSession(
        in: slotID,
        sessionID: UUID().uuidString.lowercased()
    )
    // Both exist for a slot that publishes state and asks with pending requests.
    guard let reducer = incarnation.reducer, let host = incarnation.pendingRequestHost else {
        throw CancellationError()
    }
    return ObservedSession(
        sessionHost: sessionHost,
        slotID: slotID,
        controller: incarnation.controller,
        reducer: reducer,
        host: host
    )
}
```

The slot's `presenter` is the app's primary presenter, which receives the
same calls as the reducer; a slot that renders from the snapshot only passes
a presenter that implements nothing. The slot's `authorizer` is the consent
policy of the gated tools, built over the host it asks for consent; the
menus, text lines, attachments, and workspace access of the operations go to
the incarnation's pending-request host. The `defaultOrigin` is the origin of
the turns the app starts without naming one (`ChatTurnRequest(…, origin:)`). It
also decides what the reducer keeps of a completed tool call: with `.app` only
the display metadata of its result, with any other origin the complete result
(see [Migrating to 7.0.0](#migrating-to-700)). The
closing notices of an operation, which the app presents itself (see
[Running a Line](#running-a-line)), go to `reducer.presentSessionNotice(_:)`
like any other presentation. The reducer and the pending-request host can
also be composed by hand, below the host:
`ChatSessionStateReducer(sessionID:workingDirectory:defaultOrigin:)`,
`ChatPendingRequestHost(reducer:capabilities:gatesWorkspaceAccess:)`, and the
controller initializer with the reducer as presenter, or
`controller.addObserver(reducer)` next to a presenter of the app's own: the
reducer is a `ChatSessionObserver`, a presenter that sees every event of the
controller before the channel's presenter, whatever channel drives the slot,
and `removeObserver(_:)` detaches it.

The reducer and the host are isolated to `ChatSessionActor`. Each call of
`snapshots()` returns a new stream that starts with the current snapshot and
keeps only the newest one not yet delivered: a slow view skips snapshots, never
receives them out of order, and always ends on the latest. Answer a request with
`resolve(_:answer:)`; `nil` refuses it, an answer of another kind is refused
and leaves the request open, and cancelling the task that waits refuses it too.
`cancelPendingRequests()` refuses every open request, for a view that goes
away; the host does it when the incarnation ends. A view follows the slot with
`sessionHost.incarnations(in:)` and observes the reducer of each incarnation
(`sessionHost.reducer(in:)` reads the current one); the stream of a reducer
the host created ends, after its last snapshot, when its incarnation ends.

```swift
@MainActor
final class SessionViewModel {
    private(set) var snapshot: ChatSessionSnapshot?
    private let host: ChatPendingRequestHost

    init(host: ChatPendingRequestHost) {
        self.host = host
    }

    /// Runs until the task that calls it is cancelled.
    func observe(_ reducer: ChatSessionStateReducer) async {
        for await snapshot in await reducer.snapshots() {
            self.snapshot = snapshot
        }
    }

    func answer(_ request: ChatPendingRequest, with answer: ChatPendingRequest.Answer?) async {
        await host.resolve(request.id, answer: answer)
    }
}
```

A view that keeps the last sequence it rendered catches up from the log while
the epoch is the same and no entry it misses was dropped; otherwise it rebuilds
from the snapshot:

```swift
func entries(
    after lastSeen: Int,
    epoch: UInt64,
    in snapshot: ChatSessionSnapshot
) -> [ChatTurnEntry]? {
    guard snapshot.epoch == epoch, lastSeen + 1 >= snapshot.firstRetainedSequence else {
        return nil
    }
    return snapshot.log.filter { $0.sequence > lastSeen }
}
```

Notes:

- The epoch of a reducer the host created is the epoch of its incarnation:
  it changes, and the log starts again, when the slot runs a new incarnation
  (`/sessions new`, a saved session loaded or restored from a checkpoint,
  `newSession(in:sessionID:)`); `adoptSessionID(_:in:)` keeps it. A reducer
  composed by hand advances its own epoch when its controller switches
  session in place. The log of a loaded session is rebuilt from its
  transcript, with `ChatTurnOrigin.unknown` prompts; a tool result completes
  its call by id, and a result without an id the oldest call without an id
  still open in its turn, so no restored call stays running. Sequences are
  never reused.
- The log has the byte budget of the session transcript and drops its oldest
  entries whole; `firstRetainedSequence` tells which entries it still holds.
  `notices` keeps the latest `ChatSessionStateReducer.maximumNoticeCount` (64).
- The log and the snapshot are transient: they are never saved with a session
  nor copied into a checkpoint.
- Switch over `ChatTurnEntry.Kind` and `ChatPendingRequest.Kind` with a
  `default` case, as over every public Chat enum.

## Observing the Shared Chat

The coordinator and the active agents of a session share a live, transient chat
room (see [agents.md](agents.md#messages)). An app that wants to show it, write
to it, or run the coordinator turns it asks for uses public methods of
`AgentCoreSessionRunner` (`sessionHost.runner`). The room is keyed by the
controller's `sessionID`, which the calls take as `rootSessionID`. Nothing of
the room is persisted. The Core owns the auto-trigger (mailbox polling,
batching, and the decision to offer one coordinator turn at a time); the app
renders the messages and runs the turn.

```swift
let observation = await runner.attachSharedChatObservation(rootSessionID: controller.sessionID)
await runner.setSharedChatConsumerBusy(isBusy, observation: observation)

for await event in observation.events {
    switch event {
    case let .messages(messages):
        show(messages)
    case .participantsChanged:
        await refreshRoster()
    case let .autoTrigger(trigger):
        await answer(trigger, observation: observation)
    default:
        break
    }
}
await runner.detachSharedChatObservation(observation)
```

- `attachSharedChatObservation(rootSessionID:)` returns an
  `AgentSharedChatCoordinator.Observation` (`id`, `roomID`, `events`), the
  identity of this consumer. Keep one per window.
  `detachSharedChatObservation(_:)` ends its stream and releases its busy state
  and its claimed turn, and nothing of another observer. Detach and attach
  again on every new incarnation of the session, a new or a loaded one alike,
  because loading the active saved session can keep the same `sessionID`. The
  stream also ends on its own when the Core stops the room at session teardown;
  attach again only if the session is still the app's.
- A message has a stable `AgentSharedChat.Message.id`, and the bounded room
  transcript is replayed to every observer, so keep each id once and the
  history bounded (`AgentSharedChat.maximumRetainedMessagesPerRoom`, 512, is
  the room's own bound). Make the control characters of a text inert before
  showing it: `SharedChatMentionParser.terminalSafeText(_:)`, or
  `inlineTerminalSafeText(_:)` for a one-line label.
  `SharedChatMessageLabel.route(for:participantMap:)` builds the label of the
  terminal reader, `Worker [18:05:09] → Coordinator`, from the participants of
  the roster keyed by id, and `SharedChatMessageLabel.timestamp(_:)` its
  `HH:mm:ss` clock.
- `setSharedChatConsumerBusy(_:observation:)` declares that a line of the app
  runs or waits in its queue, so the Core never offers a coordinator turn
  beside it. Declare it right after attaching and whenever it changes, in the
  order the changes happen. Another observer reporting itself idle cannot
  clear it.
- Resolve each `.autoTrigger(trigger)` with
  `resolveSharedChatAutoTrigger(id:observation:resolution:)` and `.started`.
  Run `trigger.prompt` verbatim, as a turn, only when it returns `.acquired`:
  the trigger reaches every observer of the room, and `.notAcquired` is stale.
  Run it through steps 4 to 6 of [Running a Line](#running-a-line) as a prompt
  the operator did not type (no attachments, no response-language lock); the
  app may hide the prompt. If the turn does not start (the prompt cannot be
  reserved, or a stop lands first), resolve the same trigger with `.declined`
  to give the claim back: the Core offers the same messages again.
- Between `.acquired` and the start of its turn, the observer that acquired a
  trigger must not declare itself idle by calling
  `setSharedChatConsumerBusy(false, observation:)`: an idle declaration by the
  owner releases its claim and drops the batch it has not consumed (see
  `setConsumerBusy(_:observation:)` in `AgentSharedChatCoordinator`). When the
  turn does not start, resolve the trigger with `.declined` before it declares
  itself idle. A turn that fails before it reaches the runner's `sendPrompt`
  does not consume the batch, and a host that treats it as started drops that
  batch with its next idle declaration (the terminal does the same): it gives
  the claim back with `.declined` in that case too.
- A trigger the app cannot answer, because it is busy, or because its room is
  not the one observed now (a window that closed or moved to another session),
  is not claimed: `declineSharedChatAutoTrigger(id:rootSessionID:)` returns it
  to the queue without an observation, also after the app rebound to another
  session. Declare the busy state first, so the Core does not offer the
  trigger straight back.
- `deliverSharedChatMessage(_:to:rootSessionID:messageID:)` publishes a message
  as the operator, a trusted sender that takes no room slot, and returns a
  `SharedChatOperatorDelivery`: `.delivered` with the `AgentSharedChat.Delivery`,
  `.inactiveAgent` when the one agent it names left the room, or `.failed`. Its
  `failureMessage` is the text to show for the last two. It is the path of every
  channel of ZenCODE, and works before the first prompt too. Take the
  destination from `parseSharedChatMention(_:rootSessionID:)`, or from
  `SharedChatMentionParser.parse(from:readableHandles:)` with handles you hold, and
  send the destination and text of a `.route` at once, without queueing it
  behind a running turn; a `.missingText` is input to refuse.
- `sendSharedChatMessage(text:destination:rootSessionID:messageID:)` is the bare
  publication: it checks nothing, and throws an `AgentSharedChat.Error`,
  for example `.unavailable` while the runner has no backend.
- `sharedChatMentionRoster(rootSessionID:)` returns the participants and the
  readable handles (`handleMap`) of one roster snapshot, so a join or leave
  between two reads cannot mismatch them. Pass both to
  `SharedChatMentionParser.suggestions(for:handleMap:)` for the mention list,
  and the handle map to `parse(from:readableHandles:)`. Read it again when
  `.participantsChanged` arrives.
- `SharedChatReadingBuffer` is the state machine of the reader (unread messages,
  opening, and navigation) that the terminal and the app keep: a value, bounded
  at `SharedChatReadingBuffer.capacity`, reset with its session and absent from
  every session snapshot. A session that guides others
  ([Session Tools](#session-tools)) also keeps there the messages of their
  rooms: `append(_:guidedRoute:isReaderVisible:)` keeps one with its label,
  `route(for:participantMap:timeZone:)` gives the label of any message,
  `roomMessages` leaves those of the guided sessions out, and
  `keepOnlyGuidedMessages()` prepares it for a room observed again, whose own
  messages are replayed.
- `AgentSharedChat.Destination.isCurrent(participants:)` tells whether a live
  mention still reaches its recipient: a `.direct` destination with one
  identifier is current only while it names an active agent in the roster, and
  every other destination always is.
- `SharedChatMentionParser.missingTextMessage`, `inactiveAgentMessage`, and
  `failureMessage(description:)` are the replies to a mention without text, to
  one addressed to an agent that left the room, and to one the room did not
  take; they have no line ending, and each channel adds its own.
- `deliverSharedChatMessage(_:instruction:to:rootSessionID:messageID:)` with an
  `instruction` publishes a message for the running turn of the coordinator
  alone, which reads both with the result of its next tool. No turn starts for
  it, and it works for `.coordinator` only. When the turn ends, take it back
  with `takeBackSharedChatMessage(id:rootSessionID:)`, which returns `false`
  when the turn read it. `submitSpokenRequest(_:enqueue:)` does both for a
  request by voice (see [Live calls](#live-calls)). A runtime or a backend of
  your own delivers no such message unless it implements it (on
  `AgentRuntimeBackend`: `sendSharedChatTurnMessage` and
  `takeBackSharedChatTurnMessage`), so a request by voice waits in the queue.

## Observing the Host

A shell of the app (its sidebar, its window list) renders the
`ChatShellSnapshot` of the host instead of keeping a list of its own:
`sessions`, the `ChatSessionSummary` of the session each open slot runs, by
`ChatSlotID`; `savedSessions`, the `ChatSavedSessionSummary` values of each
workspace an open slot runs sessions in, most recently saved first, by the
standardized URL of the workspace (`summary.workspace.standardizedFileURL`);
and `telegram`, a `ChatShellTelegramState` with `isConfigured` (setup configured
Telegram, by the rule the terminal offers `/telegram` with), `isPolling` (the
host's poller runs a long poll), and `drivenSlots` (the slots the linked chat
drives). `shellSnapshot` is the current value; each call of
`shellSnapshots()` returns a stream that starts with it, keeps only the
newest snapshot not yet delivered, and ends at `shutdown()` or when the host
is released:

```swift
@MainActor
final class ShellViewModel {
    private(set) var shell: ChatShellSnapshot?

    /// Runs until the host shuts down or the task that calls it is cancelled.
    func observe(_ sessionHost: ChatSessionHost) async {
        for await shell in await sessionHost.shellSnapshots() {
            self.shell = shell
        }
    }
}
```

Notes:

- The shell only aggregates what the sessions summarize and creates no
  reducer. A slot that publishes state, or that Telegram drives, shows its
  reducer's `summary`; any other slot shows a summary built from its
  incarnation with the same rules: its workspace, the saved session's name or
  one derived from the first prompt, `isGenerating` while a prompt is
  reserved, the origin of the turn generating, and a `pendingRequestCount` of
  0, since only a reducer publishes pending requests. A new or loaded session
  is one snapshot, with the new session: the slot is never shown without
  session in between.
- The saved sessions and the Telegram settings are on disk, so they are read
  only while a shell observes the host, from the first `shellSnapshots()` or
  `refreshShellSnapshot()` until the last stream ends, and off the chat
  actor; the store is only listed, never migrated, so a save in progress is
  never moved. The saved sessions of a workspace are read again when a slot
  of it starts another session and when a session of the host is saved or
  deleted, the settings and the poller together when a slot hands itself to
  Telegram, takes itself back, or closes; the poller tells nobody when a
  poll ends on its own, which shows at the next read. Nothing is read on a
  timer; `refreshShellSnapshot()` reads everything again, for example for a
  session another process saved.
- The shell snapshot is transient, like the session snapshot.

## Telegram Channel

Telegram is a channel of the slot, not a mirror of it: `/telegram on` hands
the slot to the Telegram chat that setup linked, which drives the session from
then on, and `/telegram off` takes it back. The host owns the slot's
`TelegramChannel`, created on the first activation (or earlier, unattached, by
`telegramChannelCreatingIfNeeded(in:primaryChannelDescription:)`) on the router
and poller every slot shares and kept, attached or not, for the life of the
slot; the app never builds it. The router and the poller are one per `ChatSessionHost`, so an
app runs one host per process: two hosts on the same bot would run two long
polls, and Telegram would answer the second with HTTP 409.

```swift
extension AppSession {
    /// `/telegram on`: hands the slot to the linked chat. Throws a
    /// `TelegramChannelAttachError` with a `failureText` when the session
    /// cannot be linked, leaving the app in charge.
    func startTelegram() async throws {
        try await sessionHost.activateTelegram(in: slotID, primaryChannelDescription: "app")
        presenter.show("Session driven from Telegram.")
    }

    /// `/telegram off`: takes the slot back and shows what the app missed,
    /// before anything more of the turn in progress.
    func stopTelegram() async {
        _ = await sessionHost.deactivateTelegram(in: slotID) { [presenter] catchUp in
            presenter.showCatchUp(catchUp)
        }
    }

    var isDrivenFromTelegram: Bool {
        sessionHost.activeChannel(in: slotID) == .telegram
    }
}
```

What happens at the handover:

- `activateTelegram(in:primaryChannelDescription:)` attaches the channel (a
  repeated call restarts the link), names the app in the texts sent to the
  chat, sends the chat the last `TelegramChannel.handoverContextEntryCount`
  (6) prompts and responses of the session as context, switches the slot's
  presenter and interaction host to the channel, and starts reading the
  chat. From then on the chat runs prompts, voice notes, `/plan`, `/goal`,
  `/review`, and replies to pending questions, with the composition the
  slot's hooks give (`ChatSessionChannelHooks.turnSessionConfiguration(for:controller:)`,
  by default the controller's own, with the plan progress as
  `turnsIncludeActivePlanProgress` says) and inside the environment they give the
  turn (`ChatSessionChannelHooks.runTurnFromAnotherChannel(controller:_:)`,
  by default none: the turn runs as it is; a hook that throws refuses the
  turn, which is released without starting), answers `/start`, `/help`, `/status`,
  `/changes`, `/diff`, and `/chat`, and decides the gated tools with
  `/allow`, `/always`, and `/deny`; `/undo` is refused and names the app. A
  question the session had open on the app (a tool consent, a line of text,
  an attachment) is withdrawn there and asked again in the chat, and the
  other way round at `/telegram off`. A turn in progress moves with the slot:
  the chat receives the block already streaming as context and the rest of
  the turn, and its ending is presented by whoever drives the slot when it
  ends; a turn still running from Telegram at `/telegram off` goes on
  presented to the app.
- During a turn the chat drives, the slot's presenter hands the channel what
  the controller presents, and the channel sends the chat, with no setting:
  each response, each completed reasoning block as a `💭` expandable quotation,
  the root tool calls as the lines of one activity message edited in place
  (the call's title, its outcome, and the elapsed time the Core measured,
  never its arguments or result), the task-graph card, and the sub-agent
  overview as one `🤖 Sub-agent` message per turn. The channel asks the
  controller for the sub-agent overview itself.
  What the sub-agents already showed when the chat takes the slot, in the app,
  is not sent: their responses present then stay out of the chat, and an
  overview unchanged since then creates no message; each response that comes
  later is sent once, for the life of the channel, not once per turn.
  The task-graph card comes from the controller's task-graph observer (see
  [Overviews](#overviews)): the channel starts it only for the slot of an ACP
  session, so an app starts it for its window as it does for itself. On that
  slot the channel stops it at the end of every turn it presents, publishes the
  latest graph to the turn that ends, and runs it again once the turn is
  closed, as the terminal does.
- While Telegram drives the slot the app is dormant:
  `admitLine(_:in:dormantCommands:)` admits `/telegram` and `/telegram off`,
  which take the slot back, and the commands the app keeps (`.exit` for `/exit`,
  `.browsing` for `/artifacts` and `/memory`; the default is `.exit`, and an
  app that opens the browsing commands passes `[.exit, .browsing]`; see
  [Running a Line](#running-a-line)), and a `reservePrompt(in:)` of the
  app meets `.sessionBusy` while a turn from Telegram runs.
- `deactivateTelegram(in:presentingCatchUp:)` returns the catch-up, a `ChatTelegramCatchUp`:
  the `entries` of the session's log with a sequence greater than the last
  one the app saw (`ChatTurnEntry`, oldest first; render them as a restored
  transcript, `ChatTurnEntry.transcriptMessages(from:)` turns them into
  runtime messages), the `liveAssistantText` of a response still streaming,
  `incarnationChanged` when the app started another session in the slot
  (`newSession(in:sessionID:)` or a load) while Telegram drove it (the
  entries are then the whole log of the new session), and
  `omittedOlderEntries` when the log's bound dropped entries. It is `nil`
  when Telegram did not drive the slot; the link, if any, is stopped all
  the same. Given `presentingCatchUp`, the host calls it with the catch-up
  right after the switch and before the link stops, and holds what the turn
  in progress presents until it returns, so the rest of the turn reaches
  the app after the catch-up, in order and whole; without it the app shows
  the returned catch-up itself, after what the turn presented meanwhile. A
  slot that publishes no state gets a reducer for the handover, detached once
  the catch-up is read; the log is transient either way.
- A turn still running from Telegram that the app adopted at `/telegram off` is
  stopped with `stopTelegramTurnIfReserved(_:in:)`, once `cancelPrompt(in:)` has
  returned its prompt id: the channel cancels the turn, which ends as a cancelled
  one, and the chat is told it stopped. A prompt the app reserves after the cancel
  keeps its own turn; an id that is not the channel's is ignored.
- The texts the channel has for the app (the activation text, a poll-health
  notice, a failure) arrive through `telegramChannel(in:)?.noticeSink`, with
  their `ChatSessionNoticeChannel`; without a sink they are dropped. Install
  it before the first activation to receive the activation text:
  `telegramChannelCreatingIfNeeded(in:primaryChannelDescription:)` returns the
  slot's channel, created without attaching it, for that purpose.
- `telegramStatusText(in:)` is the `/telegram` status; `isActive`,
  `linkedChatTitle`, and `sessionTopic` of the channel report the link.
- The link belongs to the slot: a new or loaded session keeps the channel and
  the handover, and `rebind(sessionID:displayName:)` moves the session's
  topic to it. `closeSlot(_:)` and `shutdown()` shut the channel down.
- For a slot whose session guides others with the `sessions.*` tools, the
  channel also asks what only the user decides in those sessions and runs the
  turns of their notices (see
  [A guide that Telegram drives](#a-guide-that-telegram-drives)). It asks one
  permission and one menu at a time: a menu that comes while another waits is
  asked after it.
- An *Always* given in the chat is saved in `permissions.json`, like one given in
  the terminal or in an app, unless the host that asks declares
  `ChatChannelCapabilities.clientOwnedApprovals`: its *Always* holds in memory for
  the session, and the file does not count for its requests.

## Voice Mode

`VoiceModeSession` (in `Voice/Mode`) is the terminal's live voice for an app
(see [Docs/voice.md](voice.md#live-voice)): the `/voice` command with the
terminal's texts, and live voice itself, where the provider of a live voice
model hears the microphone and speaks its answers. It coordinates `/live` too,
on the same microphone (see [Live calls](#live-calls)). It is `@ChatSessionActor`,
like the host, and its initializers are `nonisolated`. `VoiceModeSession()` runs
this platform's live voice controller, created at each `/voice on`;
`init(makeRealtimeController:)` takes a factory instead, so a host can run a
`VoiceModeController` of its own that records and plays nothing and asks for no
permission: the factory receives the live voice link that the host attached and
the session's `VoiceModeCallbacks`, and returns `.ready(controller)` (or
`.unavailable` with the text to show). A controller that loads something before
it can hear the microphone says so with the callbacks' `listeningChanged`; one
that never calls it is taken to listen from the moment its `start()` returns.
Earlier releases exposed more voice API than this one; its removal is a
**Breaking** entry of the [CHANGELOG](../CHANGELOG.md).

One session drives one microphone: create one for the whole app and point it
at the active window with `setHost(_:followingSessionModel:)`. Live voice runs
on the model of its host, so a new host stops a running live voice, and the
previous host is told `voiceModeDidStop()`. The new host then follows its own
model (see [Live voice](#live-voice)), unless `followingSessionModel` is
`false`, which defaults to `true`, and is told `voiceModeDidStart()` when live
voice starts on it. For another session or room in the same window, call
`targetDidChange()`: it stops the spoken answer, without changing the host and
without calling `voiceModeDidStop()` or `voiceModeDidStart()`. The session holds
its host weakly; `host` returns it, or `nil` when there is none.

```swift
@ChatSessionActor
final class AppVoice {
    let session = VoiceModeSession()

    /// The window that became active.
    func activate(_ window: some VoiceModeSessionHost) async {
        await session.setHost(window)
    }
}
```

The host, `VoiceModeSessionHost`, is the window. Its isolated requirements
run on the chat actor and return quickly: the texts (`Voice: off.` and the
others, each ending with a newline), shown with
`voiceModeShowSystemMessage(_:)` for a notice and
`voiceModeShowFailureMessage(_:)` for a failure; the lifecycle,
`voiceModeDidStart()` and `voiceModeDidStop()`; and the chat session the window
shows, `voiceModeChatSession()`, with the three live voice requirements that
come from it (see [Live voice](#live-voice)), and `voiceModeSubmit(_:)` for
what is asked for in a live call (see [Live calls](#live-calls)). Its one
`nonisolated` requirement, `voiceModeDeliverSpeakingChanged(_:)`, is called from
the controller's context, also while the window awaits the session: it puts the
start or the end of a spoken answer into the window's serialized context
without waiting for room there. From there, one at a time and in order, the
window hands it back with `speakingChanged(_:)`.

`handleCommand(_:)` runs a whole `/voice …` or `/live …` line, which
`VoiceModeCommand(line:)` parses into its mode and action (`nil` for any other
line); `resume()` resumes a paused
live voice as `/voice resume` does, e.g. from a button, also after live voice
paused itself for inactivity (see below), and a paused call as `/live resume`
does; `stop()` stops either; `interruptPlayback()`
is for `Esc`. `state` (`VoiceModeSessionState`: `isOn`, `isPaused`, `isSpeaking`,
`isStarting` while live voice is on but does not hear the microphone yet,
`isTextToSpeech`, and `isLiveCall` while what is on is a `/live` call)
is what a status bar shows and what `Esc` stops; `stateUpdates()` returns a
stream that starts with it and keeps only the newest change not yet delivered.
Nothing of it is persisted.

### Live voice

On a model that runs on a live voice provider (see
[Docs/voice.md](voice.md#live-voice)), the provider hears the microphone and
speaks by itself, and the session runs the live voice controller. On other
models `/voice on` enables local text-to-speech (`state.isTextToSpeech`).
Call `await session.readAnswerAloud(text)` once for each completed assistant
block from the active host, intermediate or final. Avoid replaying an aggregate
response after streaming. The call does nothing while off, paused or in live mode.
`VoiceModeSession.liveModelRequiredMessage` remains available to hosts that
restrict the command to live models. A window answers
`voiceModeChatSession()` with its `ChatSessionController`, `nil` by default, and
the session takes what it needs about the model from it, through three
requirements of `VoiceModeSessionHost` that a window may also implement itself:

- `voiceModeUsesRealtimeModel()`: whether the model of the window's session is
  live (`ChatSessionController.usesRealtimeVoiceModel()`), `false` without a
  session;
- `voiceModeAttachRealtimeVoice()`: attaches the live voice link of the
  window's session, which the voice session owns from then on
  (`ChatSessionController.attachRealtimeVoice()`), `nil` without a session;
- `voiceModeModelIdentifier()`: names the window's model
  (`statusModel().modelID`), so that the session tells that the model changed,
  `nil` without a session. A window that cannot name its model never ends an
  opt-out (see below).

`followSessionModel(sessionChanged:)` makes live voice follow the model of the
host: a live model starts live voice, a model that is no longer live stops it,
and any other model starts nothing. Call it whenever the window's model changes,
with `sessionChanged: true` after a model preload or when the window runs
another session, so that live voice moves to the new session; calls that arrive
while one runs are coalesced. Live voice that the user switched off with
`/voice off` (also when it was off already), or that stopped by itself after an
error, is not started again by following: only `/voice on`, or a window whose
model is another live model, ends that opt-out. A window that becomes active is
followed by `setHost(_:followingSessionModel:)`; a window that runs a
`/voice …` line passes `followingSessionModel: false`, so that the switch does
not start a live voice that the line is about to decide on.

A live voice that stays quiet for 5 minutes, or for the inactivity pause of the
model's settings (which can be none), pauses itself instead of stopping:
the controller reports it with `VoiceModeCallbacks.autoPaused`, the session's
`state.isPaused` turns `true`, the host is shown the reason, and live voice stays
on (no opt-out, no `voiceModeDidStop()`). Only the audio is released: the link
stays attached, so the tools of the live model and the agents they started are
not interrupted. `resume()` or `/voice resume` listens again.

```swift
func voiceModeChatSession() async -> ChatSessionController? {
    controller
}
```

The link, `RealtimeVoiceLink`, takes the microphone PCM16 (mono, 24 kHz) with
`sendAudio(_:)` and `endAudioStream()`, and delivers `events`
(`RealtimeVoiceEvent`: the audio to play and the provider's boundaries) and,
in order and never dropped, `conversation` (`RealtimeVoiceConversationEvent`:
the transcripts, the tool calls and the end of a response); `close()` detaches
it. `VoiceModeSession()` creates the live controller of this platform, and
`init(makeRealtimeController:)` takes a `RealtimeControllerFactory` for it. A
host that builds its own runtime backend gets a link from
`RealtimeGenerationClient.attachVoice(sessionID:authorizationTurnID:onToolWillExecute:)`,
and a runtime that implements `ChatSessionManagementRuntime` from
`attachRealtimeVoice(configuration:authorizeTool:onToolWillExecute:)`, whose
default returns `nil`: `authorizeTool` asks the consent of the channel for the
link's tool calls, and `onToolWillExecute` is awaited with each voice tool call
before it runs, like the hook of a typed turn. The `ChatSessionController` presents
the turns of the link as chat turns, as [the presenter](#presenter) describes.

### Live calls

`/live` is a call with GPT-Live about the session of `voiceModeChatSession()`
(see [Docs/live.md](live.md)). A host that runs its lines with `handleCommand(_:)`
and answers that requirement has it; without a session `/live` says that it needs
one. It also needs the installed and enabled feature that offers the call, as in
the terminal. The session starts a call on command only.
`followSessionModel(sessionChanged:)` moves it when `voiceModeChatSession()` is
another controller, and ends it when a live model is selected.
`setHost(_:followingSessionModel:)` stops it like any controller: to keep a call
on its session while another window is active, leave the host where it is, as the
macOS app does.

To offer the command, add `VoiceModeSession.liveCommandDescriptor` to the
`commandRegistry`, and give it the facts of
`ChatSessionController.accountCommandFacts()`: it is seen with
`.chatGPTSubscription`, and `.subscriptionAccounts` comes with the same call.
Read them when the model, agent, or session changes, not at every key.

A call shows the screen its session shares, which the controller reads from its
runtime with `ChatSessionManagementRuntime.sharedScreen(sessionID:)`. A runtime
of your own returns its latest image there (`LiveCallScreen`); the default
returns `nil`, and the call sees no screen.

#### Requests by voice

What the user asks for in a call is a `ChatSpokenRequest`: its `text`, and a
`turnInstruction` that the chat does not show. The voice session gives it to
`controller.submitSpokenRequest(_:enqueue:)`, which hands it to the turn that
runs or, when none can take it, calls `voiceModeSubmit(_:)` of your host. The
default refuses, so implement it to take requests. It must:

- put the request in the queue of the prompts of `voiceModeChatSession()` and
  return at once: `.started`, `.queued(position:)`, or `.refused` with one or
  more whole sentences for the user;
- never wait for the turn that runs. It is also called from inside that turn,
  right before it ends, and once the call is over.

The line of a request is not a typed one. Never run it as a command or read it
for `@mentions`; offer it to `pendingReplyAction(for:)`, and pass the request in
`ChatTurnRequest(spokenRequest:)`. Then tell the controller what happened:

- before you start a request that waited, ask `spokenRequestRefusal()`: no
  request starts a turn while `/plan approve` waits for its goal;
- when you do not run a queued request, for that reason or another, such as the
  user removing it, call `spokenRequestWasRefused(_:reason:)`. Show the refusal
  in the chat, unless the user made it;
- when its line ran, however it ended, call `spokenRequestLineDidEnd(_:)`, so
  that the call does not wait for ever for a turn that never started.

`ChatSessionObserver.spokenRequestWasNotRead(_:outcome:)` tells an observer of a
request that a turn did not read, or that no turn starts for.

```swift
@ChatSessionActor
extension AppWindow {
    /// `lines` is a `ChatPromptQueue<ChatSpokenRequest?>`, `nil` for a typed
    /// line. `runNextLineIfIdle()` starts a task and does not wait for it.
    func voiceModeSubmit(_ request: ChatSpokenRequest) async -> SessionToolSubmission {
        let startsNow = !isRunningLine && lines.isEmpty
        guard lines.enqueue(ChatQueuedPrompt(text: request.text, origin: request)) else {
            return .refused("The prompt queue is full, so nothing was done about this request.")
        }
        let position = lines.count
        runNextLineIfIdle()
        return startsNow ? .started : .queued(position: position)
    }

    /// Runs a request that was taken from the queue.
    func run(_ request: ChatSpokenRequest) async {
        if let reason = controller.spokenRequestRefusal() {
            await showFailure("a request by voice was not done: \(reason)")
            await controller.spokenRequestWasRefused(request, reason: reason)
            return
        }
        // Steps 3 to 6 of "Running a Line", with `spokenRequest: request`.
        await runPrompt(request.text, spokenRequest: request)
        await controller.spokenRequestLineDidEnd(request)
    }
}
```

## Session Tools

The `sessions.*` tools let a session work on the other sessions of the app: list,
open, prompt, message, inspect, read, answer, stop, and show them. The runtime
declares them and the app runs them; without a host they do not exist. The
macOS app and the terminal chat of `zen` are built on them (see
[Session Tools](architecture.md#session-tools) for the whole contract).

The host is a `SessionToolHost`: its closure gets each call and returns what the
model reads. When the app must know which session calls, give each slot a host
of its own with `ChatSlotDescriptor.sessionToolHost`, as the macOS app does.
Such a slot always runs on a [dedicated runner](#composition), built with it:

```swift
@ChatSessionActor
func openGuidingSlot(
    on sessionHost: ChatSessionHost,
    workspaceURL: URL,
    presenter: any ChatSessionPresenter,
    interactionHost: any ChatInteractionHost,
    authorizer: ChatToolConsentAuthorizer
) throws -> ChatSlotID {
    let tools = SessionToolHost(instructions: SessionToolSurface.app.instructions) { call in
        guard call.tool == .list else {
            throw SessionToolError("\(call.tool.rawValue) is not available in this app.")
        }
        return "No other session is open."
    }
    return try sessionHost.openSlot(ChatSlotDescriptor(
        identity: .window("guide"),
        workingDirectory: workspaceURL,
        presenter: presenter,
        interaction: .host(interactionHost),
        authorizer: authorizer,
        sessionToolHost: tools
    ))
}
```

A `sessionToolHost` passed to `makeSessionRunner` instead answers for every slot
that brings none, whichever session calls.

- The tools are in the `sessions` tool group
  (`TerminalToolSelectionCatalog.sessionsKey`): put it in the tools of the
  session's agent profile or in `selectTools(keys:)`.
  `ChatSessionController.offersSessionTools` says whether the model of the
  session can call them now.
- `SessionToolHost.init(surface:instructions:run:)`: `surface`, `.app` by
  default, words the tool descriptions; `instructions`, `nil` by default, is a
  section of the system prompt for a session that may call one of the tools.
  `SessionToolSurface.instructions` is the text of the macOS app or of the
  terminal, and states their rules.
- The core enforces no rule between sessions. Which session a call may write to,
  and whether a guided one may guide, is up to the app. The macOS app gives a
  session one guide, and a guided session guides none.
- The calls ask no consent, so the app is responsible for what each one does.
  The exception is a session with a read-only grant: `sessions.open`,
  `sessions.send`, `sessions.message`, and `sessions.answer` first ask its
  authorization handler, and do not reach the host unless it approves them.
  Tool consent, access to a folder, and attachments stay the user's: never give
  them from a call. So do the menus of the commands the user runs, which the app
  tells apart by who opened the request.
- Delegated agents do not have the tools.
- `call.arguments` is not checked against the schema of the tool: read it with
  `SessionToolArguments`. Throw `SessionToolError` to tell the model why a call
  did nothing.

Use the shared types where they fit:

| Type | What it does |
| --- | --- |
| `SessionToolTargets` | Resolves the project, agent, and model a call names |
| `SessionToolPrompt` | Turns a prompt into the line to run, and refuses the slash commands a call must not send. The description of `sessions.send` offers `/exit`, so read its prompt with `line(for:acceptsExit: true)` and close the session when the line is `exitCommand`; read the first prompt of `sessions.open` with `line(for:)`, which refuses it |
| `SessionToolAnswer` | What `sessions.answer` gives a request; it refuses the kinds only the user decides (`ChatPendingRequest.Kind.isUserOnly`) |
| `SessionToolReply`, `SessionToolSubmission`, `SessionToolStop` | The line of `sessions.list`, and the answers of the calls that act on a session |
| `SessionToolFacts`, `SessionToolText` | The text of `sessions.status` and `sessions.read` |
| `SessionToolNews`, `SessionToolEvent`, `SessionToolChatMessage` | What is news of a guided session, the messages of its shared chat included, and whether the guiding one started it |
| `SessionToolNotices` | Holds what the model is told and writes the prompt of the turn that tells it |
| `SessionToolNoticeText` | The words of a notice, and `screenLine(project:title:label:)` and `screenName(project:title:)` for what the user reads |
| `SessionToolUserRequest`, `SessionToolUserAnswer`, `SessionToolNoticeSource` | What a guide that Telegram drives hands to its slot (see [A guide that Telegram drives](#a-guide-that-telegram-drives)) |

To tell the guide, keep a `SessionToolNews` for each guided session, report to it
what happens there, and give the events it returns to
`SessionToolNotices.receive(_:from:headline:)`. For the new messages of its
shared chat call `sharedChatDidGrow(_:participants:title:)`, and show the `chat`
of each event in the guide, for example with
`SharedChatReadingBuffer.append(_:guidedRoute:isReaderVisible:)` and the route
followed by `screenName`. After an event that
`startsTurn`, wait until the guide is free: no line runs or waits,
`ChatSessionController.awaitsReply()` is `false`, and its live voice is quiet.
Then run the prompt of `beginTelling()` as a turn whose prompt does not show,
and call `endTelling(isTold:)`. While Telegram drives the guide, its channel
runs that turn instead (see below).

### A guide that Telegram drives

While Telegram drives the slot of a guide, its user is not at the app. The
guide's `TelegramChannel` then asks in the chat what only the user can decide in
the guided sessions, and runs the turns that tell of them. Give the slot both,
also while Telegram does not drive it:

- **Requests.** For each event with a `userRequest`, call
  `addGuidedRequest(_:of:named:in:answer:)` with the slot of the guide, a key of
  the guided session, and `screenName(project:title:)`. It returns `true` while
  Telegram drives the slot: do not give that event to
  `SessionToolNotices.receive(_:from:headline:startsTurnForUser:)` then, as the
  chat asks it already. Call `removeGuidedRequest(_:in:)` at the
  `requestEnded` of the request, `removeGuidedRequests(of:in:)` when a guided
  session closes or is guided no more, and `removeGuidedRequests(in:)` when the
  guide has none. Make these calls in order: an addition and a removal that
  follow each other must not swap places.
- **Answers.** `answer` is called at most once, with what the user decided in
  the chat, or a refusal when a permission got no reply in time; a folder that
  the user already approved with *Always* is granted without asking. Resolve the
  request of the guided session with it
  (`ChatPendingRequestHost.resolve(_:answer:)` and
  `SessionToolUserAnswer.requestAnswer`). It is the user's own decision, which
  may give a consent: never make a `SessionToolUserAnswer`, or call `answer`,
  from a call of the model.
- **Notices.** Give the slot a `SessionToolNoticeSource` with
  `setNoticeSource(_:in:)`, and call `noticesAreReady(in:)` when you have news
  to tell. `begin` returns the prompt of `beginTelling()`, or `nil` when there
  is nothing to tell or a turn of your own is telling; `end` is called once for
  each prompt, with `.told`, `.failed`, or `.notStarted`. Call
  `endTelling(isTold:)` with `true` for `.told` only. The channel asks again by
  itself after `.notStarted`. After `.failed`, call `noticesAreReady(in:)` only
  for a new notice, or the failing turn starts over and over.

While Telegram drives the guide, pass `startsTurnForUser: true` to `receive`,
so that a request that the chat cannot ask is told in a turn.

## Full Access

The terminal's Ctrl+G switches the runner between two access modes
(`AgentLocalExecAccessMode`, `.standard` and `.fullAccess`); an app offers the
same switch through the runner of its host (`sessionHost.runner`), or, for a
slot with a dedicated runner (`usesDedicatedRunner`), through
`sessionHost.runner(in:)`, which switches that slot's sessions alone:

- `localExecAccessMode()` returns the current mode, and
  `toggleLocalExecAccessMode()` switches to the other one and returns it.
- The mode is runner-wide: it applies to every session of every slot on that
  runner, also to a turn that runs, from its next tool call. It is transient
  and never persisted: a new runner starts in `.standard`.
- While it is `.fullAccess`, the runner admits every gated tool call
  (`local.exec`, the destructive tools, and the calls a feature wants approved)
  without calling the tool authorization handler, so the host's consent is not
  asked for them. It does not enable disabled tools. The commands of
  `local.exec` then run without the [command sandbox](#command-sandbox).
- `ChatSessionNoticeText.localExecAccessModeChangeText(_:)` is the message the
  terminal writes after a switch, trailing newline included; show it wherever
  the change applies.

```swift
let mode = await sessionHost.runner.toggleLocalExecAccessMode()
let message = ChatSessionNoticeText.localExecAccessModeChangeText(mode)
```

## Command Sandbox

This is the sandbox that ZenCODE puts around the commands of `local.exec` that
nobody approved, in every host. For an app that is itself sandboxed, see
[Sandbox Contract](#sandbox-contract). The rules, what a sandboxed command can
write and reach, and the limits are in the
[ZenCODE guide](zen.md#command-sandbox).

A process can confine only itself, so for each sandboxed command ZenCODE starts
the host program again as the helper, which enters the sandbox and becomes the
command. To have the sandbox, a program calls
`CommandSandboxHelper.runIfRequested()` first in its `main`, before it reads its
configuration, writes anything, or creates a thread. **Without the call there is
no sandbox, and no error:** the authorization handler is asked for every
command, as for any tool that needs consent, and an approved command runs
unconfined. A `DirectToolExecutor` built without a handler then runs every
command unconfined.

The type is public in `ZenCODERuntime`, which `ZenCODECore` re-exports, so
either import sees it. In a SwiftUI app, `@main` moves from the `App` to a type
that makes the call and then starts the app:

```swift
import SwiftUI
import ZenCODECore  // or ZenCODERuntime

@main
enum AppEntryPoint {
    @MainActor
    static func main() {
        // Returns only when the program was not started as the helper.
        CommandSandboxHelper.runIfRequested()
        MyApp.main()  // the `App` of the host, without `@main`
    }
}
```

**Consent.** For a command that can stay in the sandbox, the executor only has
to know whether it is already approved, without asking anybody. It calls the
authorization handler with `AgentToolAuthorizationContext.preapprovalCheck` set
to an `AgentToolPreapprovalCheck`. `ChatToolConsentAuthorizer` answers it from
the earlier decisions, without asking its host, and a command that is not
approved runs in the sandbox. A handler of your own that remembers decisions can call
`answer(isApproved:)` and return the same value at once: `false` runs the
command in the sandbox, `true` runs it without. A handler that does not answer
decides as for any request: an approval runs the command without the sandbox,
and a refusal runs nothing. Once the check has an answer, the handler has
nothing left to decide. So a handler that calls `ChatToolConsentAuthorizer`
must return its result as it is while the check is set, and not ask the user
itself afterwards: the command would run in the sandbox whatever the user
says. A call with `unsandboxed` is an ordinary request,
whose title ends with `outside the sandbox`; a `DirectToolExecutor` without a
handler runs it unconfined.

- The workspace a sandboxed command can write is the working directory of its
  session, with the additional roots of an ACP session.
- `commandSandboxEnabled` in `settings.json` turns the sandbox off
  (`AgentSettingsManifest.commandSandboxEnabled`).
- The public `DirectExecJobRuntime.startBackgroundJob` runs its job without a
  sandbox: authorizing it is up to the caller.
- **macOS.** A host that is itself sandboxed has no command sandbox. The helper
  starts from the path of the running program, so no sandboxed command can write
  or replace that executable and its libraries that are not of the system, nor
  move or replace a folder on the way to them. If an update moved it, there is no
  sandbox until the program restarts. Sandboxed commands get no `DYLD_`
  variable.
- **Linux.** It needs Linux 6.2 or later with Landlock enabled, unprivileged
  user and network namespaces, and an arm64 or x86_64 processor. The helper
  starts through `/proc/<pid>/exe`, which an update does not change.

## Sandbox Contract

A sandboxed app uses the existing API as follows; there is no separate sandbox
switch.

- **Support directory.** Configure it before anything reads the settings
  (see [Composition](#composition)).
- **Hosted models and agent profiles.** With a hosted configuration the model
  catalog lists `hostedModels` instead of `settings.json`, and
  `availableAgents()` returns `hostedAgentProfiles` instead of `agents.json`.
  Keep `cacheAgentProfiles` at its default `true`, which sets
  `hostedAgentProfiles`. No model or thinking choice is written to the
  settings.
- **No `local.exec`.** Leave the `shell` tool group (`local.exec` and
  `exec.job`) out of the tools of the hosted agent profiles and out of
  `selectTools(keys:)`. Sandboxes of macOS do not nest, so `local.exec` has no
  [command sandbox](#command-sandbox) there: an approved command runs with the
  limits of the app alone.
- **No feature runtime.** Pass `featureRuntime: nil` to
  `ChatSessionEnvironment`: the tool catalog lists no optional feature.
- **No tool consent.** Declare a host without `.toolConsent`. The host is then
  never asked, and `ChatToolConsentAuthorizer` refuses every request with a
  diagnostic, unless an earlier approval covers it: a request exists only
  because a tool call needs consent, whatever its name.
- **Channel commands.** `/voice`, `/live`, the optional features (`/feature`),
  and `/cron` are channel commands, outside the Chat API; an app
  runs `/voice` and `/live` lines through its own `VoiceModeSession` (see
  [Voice Mode](#voice-mode)), and `/feature` and `/cron` lines through the
  `ChannelFeatureCommand` and `ChannelCronCommand` runners of `ZenCODECore`,
  as the macOS app does (see [architecture.md](architecture.md)). With the
  default `commandRegistry` (`ChatCommandRegistry.sharedDescriptors`) those
  lines answer as unknown commands, and `/tools logs` answers
  `.channelCommand`: the host handles it itself or declines it (the macOS app
  does not offer it and answers that it is not available in the app). Tool
  calls are not written to the system log: the terminal shows the in-memory
  history of the session's tool calls, which is not part of the Chat API, and
  only the terminal's own runner records it. A runner built with
  `ChatSessionRuntimeFactory.makeSessionRunner` or `AgentCoreSessionRunner.init`
  records no tool call, so a host has no such history to read. The Chat layer
  starts no process.

## Migrating to 13.0.0

From 12.x to 13.0.0 the public API of `Sources/ZenCODERuntime/Chat` lost one
property:

- `ChatMemoryBrowser.graphTarget` is removed in 13.0.0, with its type
  `MemoryGraphTarget`: the Assistant has no global memory any more, so the graph
  of a browser is always the one of `ChatMemoryBrowser.workspace`. Use
  `workspace`.

Outside the Chat API, which semantic versioning does not cover, 13.0.0 removes
and changes more symbols. Among them, `MemoryService` and `MemoryToolContext`
take `workspaceRootURL` instead of a graph target, and nine methods of
`DirectSubAgentRuntime`, such as `listAgents` and `waitForAgents`, require
`rootSessionID:`. Read the **Breaking** entries of 13.0.0 in the
[CHANGELOG](../CHANGELOG.md).

## Migrating to 12.0.0

From 7.x to 12.0.0 the public API of `Sources/ZenCODERuntime/Chat` lost one
symbol, and one type that 10.x added lost three members:

- `ChatToolConsentAuthorizer.gatedToolNames` is removed in 12.0.0, and nothing
  replaces it. The authorizer used to allow at once a request for a tool outside
  that set; now it asks for every request it receives, whatever tool it names,
  unless an earlier decision covers it. Delete any check against the set, and
  pass the authorizer only the requests the runtime sends to its authorization
  handler.
- `ChatMemorySearchQuery.terms`, `searchableText(of:)`, and `matches` are
  removed in 11.0.0: the search is the one of `memory.search`, no longer a
  filter of the entries. Call `ChatMemoryBrowser.search(_:)`, which answers a
  `ChatMemorySearchResult`.

The requirements that `ChatSessionPresenter` and `ChatInteractionHost` gained
have a default implementation, so a type that conforms to them compiles as it
is. The public enums gained cases: keep a `default` case in every `switch`.

Outside the Chat API, which semantic versioning does not cover, 9.0.0 removed the
dictation API of the voice mode, with the requirements of `VoiceModeSessionHost`
that served it, and other releases removed more symbols. Read the **Breaking**
entries of the [CHANGELOG](../CHANGELOG.md) from 8.0.0 on.

## Migrating to 7.0.0

7.0.0 is a major release with two breaking changes in the public Chat API (see
the **Breaking** entries of the [CHANGELOG](../CHANGELOG.md) and *Breaking
changes in 7.0.0: Chat API* under the
[Compatibility Contract](architecture.md#compatibility-contract)).

### `ChatPlanGenerationError`

`ChatPlanGenerationError` has two cases left, `plannerOutputUnavailable` and
`sessionHistoryUnavailable`. `structuredTasksUnavailable` and
`unexpectedStructuredTasksForQuestions` are removed: a `switch` or a `catch`
that names either one no longer compiles, and nothing replaces them, because no
`/plan` turn emits them any more. The Planner's own output is the response of
the turn; the controller reads the structured points from that text (one plan
per `Piano N/M` section, see [planner.md](planner.md)), a plan without readable
points stays text-only and receives one task at approval, and Planner questions
stay a discussion that waits for the operator's answer. The coordinator
registers no task in a `/plan` turn, and a Planner still working when the
coordinator ends its turn is awaited. Delete the two branches and keep a
`default` case, as for every public Chat enum:

```swift
switch error {
case .plannerOutputUnavailable:
    retryPlanning()
case .sessionHistoryUnavailable:
    reportPlanNotRecorded()
default:
    show(error.localizedDescription)
}
```

### Tool results in the snapshot of an `.app` reducer

A `ChatSessionStateReducer` whose `defaultOrigin` is `ChatTurnOrigin.app` (the
reducer of a slot opened with `defaultOrigin: .app`, see
[Observing a Session](#observing-a-session), or one composed by hand with it)
keeps only the display metadata of each completed tool call in its log, and so
in the `log` and `activity` of the snapshot it publishes:

- the `summary`, the `status`, and the `elapsed` time of the
  `DirectAgentToolResult` stay;
- its `output` (and the `modelOutput` that follows it), its `attachments`, and
  its `fileChanges` are emptied;
- a call that failed keeps its `output`, the description of the error: a status
  other than completed, a `Tool error:` output, or a `local.exec` that ended
  with a non-zero exit code. Its attachments and file changes are still
  emptied.

The reduction applies where the reducer appends the entry, so a live completion
and an entry of a restored log (`presentRestoredLog(_:)`) are reduced alike,
before the log or its projections hold them. It follows the reducer's
`defaultOrigin`, not the origin of each turn. A reducer with another origin
(`.local`, `.acp`, `.telegram`, `.unknown`) keeps the complete results. Nothing
else is reduced: the controller's transcript, what the presenters receive, the
file artifacts of the snapshot (`fileChanges`, including `turnSummary` and
`artifactHistory`), and the saved sessions are as before.
`DirectAgentToolResult.metadataOnly(for:)` is the public function that applies
the reduction.

A host that read the output, the attachments, or the file changes of a
completed call from `snapshot.log` or `snapshot.activity` must consume the
result from its primary presenter, the slot's `presenter`, instead of from the
snapshot that projects it. `presentToolCallCompleted(_:result:)` receives the
original `DirectAgentToolResult` of each live call, whatever the reducer keeps
of it, and `presentRestoredLog(_:)` the entries of a restored session. A
restored result is only what the saved transcript kept: its output and
attachments, a summary taken from the first line of the output, and no file
changes or elapsed time. If the view needs to retain payloads, keep only the
fields it uses in bounded host state, and render the rest from the snapshot.

The macOS app of this repository is such a host: its conversation rows keep the
metadata of a call and the description of the error of a failed one, and
nothing else.

## Compatibility

The public API of `Sources/ZenCODERuntime/Chat`, exposed both by
`ZenCODERuntime` and, through the re-export, by `ZenCODECore`, follows
semantic versioning (see
[Compatibility Contract](architecture.md#compatibility-contract)). From 7.0.0
it comprises:

- the session host: `ChatSessionHost` (with `RuntimeSessionDisposition`),
  `ChatSlotDescriptor`, `ChatSlotIdentity`, `ChatSlotInteraction`,
  `ChatSlotID`, `ChatSessionIncarnation`, `ChatSessionOperationState`,
  `ChatPromptReservation`, and `ChatSessionHostError`, with the shell
  (`ChatShellSnapshot` and `ChatShellTelegramState`);
- the controller, `ChatSessionController`, and its contracts:
  `ChatSessionEnvironment`, `ChatSessionPresenter`, `ChatSessionObserver`,
  `ChatInteractionHost` with `ChatChannelCapabilities`,
  `ChatSessionChannelHooks` with `ChatIncarnationChange`,
  `ChatSessionRecreationReason`, and `ChatSelectionCommand`,
  `ChatToolConsentAuthorizer`, `ChatConsentCommandLine`, `ChatConsentText`,
  `ChatSessionRuntime`, and `ChatSessionManagementRuntime`; the turn
  (`ChatTurnRequest`, `ChatTurnResult`, `ChatTurnFailure`, and `ChatTurnPurpose`), with
  `ChatSpokenRequest` and `ChatSpokenRequestOutcome` for what is asked for by voice; the notices
  (`ChatSessionNotice` with its payloads, and `ChatSessionNoticeText`); the
  outcomes (`ChatCommandOutcome`, `ChatSelectionOutcome`,
  `ChatSessionOperationOutcome`, and the others); the overviews
  (`ChatTaskGraphOverview` and `ChatSubAgentOverview`); the sub-agent
  transcript (`ChatSubAgentTranscript`); `ChatModelCatalog`;
  `ChatCommandRegistry`, `ChatCommandDescriptor`, and `ChatCommandContext`;
  `ChatPromptQueue` and `ChatQueuedPrompt`; `SharedChatMentionParser` and
  `SharedChatMessageLabel`; and `ChatSessionRuntimeFactory`;
- the memory delete: `ChatMemoryDeleteOutcome`, the outcome of
  `ChatMemoryBrowser.delete(ifUnchanged:proceed:)`;
- the observable state: `ChatSessionStateReducer`, `ChatSessionSnapshot` with
  `ChatTurnState`, `ChatFileChangesState`, and `ChatSessionSummary`,
  `ChatTurnEntry` with `ChatTurnOrigin` and `ChatTurnPhase`,
  `ChatPendingRequestHost`, and `ChatPendingRequest`;
- the Telegram channel: `TelegramChannel` (with `SessionTopic`),
  `TelegramChannelAttachError`, `ChatSlotChannel`, `ChatSlotAdmission`, and
  `ChatTelegramCatchUp`, with the host's
  `activateTelegram(in:primaryChannelDescription:)`,
  `deactivateTelegram(in:presentingCatchUp:)`, `telegramStatusText(in:)`,
  `activeChannel(in:)`, `telegramChannel(in:)`,
  `telegramChannelCreatingIfNeeded(in:primaryChannelDescription:)`,
  `stopTelegramTurnIfReserved(_:in:)`, and
  `admitLine(_:in:dormantCommands:)`, with `ChatSlotAdmission.DormantCommands`; the
  channel's `stoppedNoticeText`; and, for a slot that guides others, the host's
  `addGuidedRequest(_:of:named:in:answer:)`, `removeGuidedRequest(_:in:)`,
  `removeGuidedRequests(of:in:)`, `removeGuidedRequests(in:)`,
  `setNoticeSource(_:in:)`, and `noticesAreReady(in:)`, with
  `SessionToolNoticeSource`;
- live voice and live calls, in `Voice/Mode`: `VoiceModeSession` with
  `VoiceModeSessionHost` and `VoiceModeSessionState`, `VoiceModeCommand`, and the
  controller contract its factory uses (`VoiceModeController`,
  `VoiceModeCallbacks`, and `VoiceModeControllerCreation`), with the live voice
  requirements of the host (see [Live voice](#live-voice) and
  [Live calls](#live-calls)).

The rules:

- additions arrive in minor releases, and breaking changes only in major
  releases;
- public enums are not `@frozen`: a minor release may add cases, so switch
  over them with a `default` case (`ChatCommandAction`, `ChatSessionNotice`,
  `ChatIncarnationChange`, `ChatSessionHostError`, and the others);
- the `@ChatSessionActor` isolation is part of the contract;
- `LocalExecPermissionAuthorizer` and `ACPPermissionBroker` are not
  deprecated: they are the terminal's and ACP's adapters over
  `ChatToolConsentAuthorizer`, which an app uses directly;
- `ChatCommandFence`, `ChatPlanningCommandPolicy`, `ChatSessionStateStore`,
  and `ChatCommandState` are internal.
