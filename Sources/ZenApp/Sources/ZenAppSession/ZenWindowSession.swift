//
//  ZenWindowSession.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  One session of the app's window: one slot of the session host, its
//  observable state, and the operator's actions on it.
//

import Foundation
import Observation
import ToolCore
import ZenCODECore

/// One session of the app's window (``ZenWorkspaceWindow``), which these notes
/// call the window as if it had one of its own: one slot of the app's
/// `ChatSessionHost`, which runs one incarnation at a time (a new or loaded
/// session replaces it).
///
/// The window renders the state of the current incarnation's reducer: the
/// closed rows (``transcript``), the block still streaming (``liveThought``,
/// ``liveAssistantText``), the status bar (``status``), and the request it
/// waits for (``pendingRequest``), with the point of the window its menus
/// open over (``pendingRequestAnchor``). Each is published on its own and
/// assigned only when it changes, so a streamed token touches the live block
/// alone.
/// A prompt a command built (`/plan`, `/goal`, `/review`, an approved plan, a
/// Planner continuation) is hidden, as in the terminal: its turn shows, its
/// prompt does not. A reply the operator typed that the session absorbs (the
/// goal of `/plan approve`, a Planner question, a `/goal` workflow) shows as
/// their prompt, a local row, while the prompt it built stays hidden.
///
/// Lines run through one serial executor, as in the terminal: one line at a
/// time (a turn, or a command that waits for an answer); a command that runs
/// while a prompt is generating runs beside it, a prompt waits in
/// ``queuedLines`` (at most ``queueCapacity``), any other command is refused,
/// but a `/exit` of the session that guides this one, which waits there too.
///
/// The file artifacts of the transcript show in the artifacts sidebar
/// (``fileArtifacts``), which only the operator shows and hides
/// (``toggleArtifactsSidebar()``, `/artifacts`). Each entry starts unread
/// and stays so until the operator opens its card
/// (``markArtifactRead(id:)``); showing or scrolling the sidebar is not
/// reading. ``unreadArtifactCount`` counts them, for the toolbar's badge. The
/// state belongs to the presentation: transient, never saved, kept when the
/// sidebar closes and when a row updates, and emptied with a new or loaded
/// session.
///
/// The same sidebar shows the project memory of the session's agent instead
/// (``memorySidebar``), which only the operator shows and hides
/// (``toggleMemorySidebar()``, the bare `/memory`): one content at a time
/// (``sidebarContent``), and showing one replaces the other.
///
/// The sidebar shows the task graph of the session too (``taskGraph``), which
/// only the operator shows and hides (``toggleTasksSidebar()``, the bare
/// `/tasks` and its list actions). The graph is not a row of the transcript:
/// ``taskChangeCount`` counts the changes made to it while the sidebar did not
/// show it, for the toolbar's badge, and drops to zero as soon as it does. The
/// graph restored with a loaded session is not a change. Both are transient
/// state of the window: never saved, and reset with a new or loaded session.
/// A change never opens the sidebar.
///
/// The window observes its session's shared-chat room (``sharedChat``): the
/// messages for the operator show in the reader, one at a time
/// (``toggleSharedChatReader()``, ``navigateSharedChat(_:)``); a message for
/// the coordinator runs a hidden coordinator turn once the window is idle, as
/// any line of the executor; and a line that starts with a live `@mention`
/// (``mentionSuggestions``) is sent to the room at once, even while a line
/// runs, never queued. The reader shows only while the operator opens it; the
/// messages not read yet are counted (``sharedChatUnreadCount``), for the
/// badge of the toolbar's Chat button, and never open it. The reader and the
/// roster are transient state of the window: never saved, and reset with a new
/// or loaded session.
///
/// The window has tabs (``tabs``): the conversation (``ZenWindowTab/chat``),
/// always first and never closed, then the transcript of each sub-agent the
/// operator opened (``openSubAgentTab(_:)``), in the order they were opened,
/// each followed by its own ``ZenSubAgentTranscriptModel``, which keeps what
/// it read for as long as the tab stays open and knows whether its tab is
/// the selected one. Only the operator opens and selects tabs; the commands
/// the operator launches (``run(_:menuAnchor:)``, the session operations)
/// select the conversation before they start, so their result shows; a new
/// or loaded session closes the sub-agent tabs and selects the conversation,
/// and closing the window stops them. The tabs are transient state of the
/// window: never saved.
///
/// The window's slot runs on a runner of its own (``runner``), a sibling of
/// the host's runner that the host owns and shuts down with the slot: the
/// model, agent, thinking level, tools, and skills of its sessions change
/// while the sessions of the other slots run, without restarting them.
///
/// The access mode (``ZenWindowStatus/localExecAccessMode``, the terminal's
/// Ctrl+G) is the session's own: ``toggleFullAccess()`` changes it on the
/// window's runner only, and the status bar shows the change with a message
/// row. Its sub-agents run on the same runner, so they follow it. A session
/// that opens, also one that another session opens, starts in the default
/// mode, and the mode is never persisted.
///
/// `/telegram on` hands the window's slot to the Telegram chat that setup
/// linked, as in the terminal: the chat drives the session, and the window is
/// dormant (``isDrivenFromTelegram``). It still shows the session live
/// through the reducer, but runs only `/telegram`, `/telegram off`, `/exit`,
/// `/artifacts`, and `/memory` (the host refuses every other line), refuses a
/// live mention, the access-mode switch, attachments, and the sidebar's loads
/// and deletes with `ChatSlotAdmission.dormantRefusalText`, keeps its queue
/// whole, stops nothing, and leaves the room's coordinator turns to the chat.
/// The texts the channel has for the window arrive as message rows.
/// `/telegram off`
/// takes the slot back, with no catch-up (the window showed it all live); a
/// turn from Telegram still running then is adopted: it counts as the
/// window's line until its reservation is released
/// (``adoptedTelegramPromptID``), and Stop stops it.
///
/// A control that launches a command asks ``refusesNow(_:)`` whether the
/// window would refuse it now (a command that does not run while a prompt is
/// running, with a line running) and shows itself disabled meanwhile; the
/// refusal itself, and its message, are unchanged.
///
/// Voice (`/voice` and `/live`, ``ZenAppRuntime/voiceState``) is the app's, one
/// for every session, and follows the active one
/// (``ZenAppRuntime/activeVoiceWindowID``); the window is its host there
/// (``ZenWindowVoiceHost``). While it is the active one and its model is a
/// live voice model, the provider hears the microphone and speaks its
/// answers. On a model that is not live, `/voice on` reads aloud the new
/// answers of the tab the window shows: the conversation's, or those of the
/// sub-agent whose tab is selected (``ZenSubAgentTranscriptModel``), and
/// `/live` opens a call with GPT-Live about the session, which stays on it. Esc
/// (``handleEscape()``) stops the spoken answer and leaves the draft alone.
///
/// Stop (``stop()``) during a turn asks first (``stopQuestion``), and what to
/// stop while sub-agents of the session work, as the terminal's Esc.
///
/// With the Sessions group of `/tools`, off by default, the session guides
/// other sessions of the window with the `sessions.*` tools
/// (``hasSessionTools``, ``ZenSessionGuide``). A guided session knows which one
/// guides it (``guidingSession``); the user goes on working in both. While
/// Telegram drives the one that guides, its chat also asks what only the user
/// can decide in the guided ones, and runs the turns that tell of them.
///
/// Every action returns at once; the work runs in tasks that hop to the chat
/// actor.
@MainActor
@Observable
public final class ZenWindowSession: Identifiable {
    /// The capabilities of a window's pending-request host.
    public nonisolated static let capabilities: ChatChannelCapabilities = [
        .toolConsent, .serialConsentDialogs, .liveFileArtifacts, .singleChoice,
        .multipleChoice, .focusedMultipleChoice, .textInput, .externalOpen,
        .attachmentPicker,
    ]
    /// The prompts that wait at most, as in the terminal
    /// (`ChatPromptQueue.defaultCapacity`).
    public nonisolated static let queueCapacity = ChatPromptQueue<String>.defaultCapacity

    public nonisolated let id: UUID
    /// The working directory of every session of the window.
    public nonisolated let workspace: URL
    /// The window's slot in the host.
    public nonisolated let slotID: ChatSlotID
    /// The runner the slot's sessions run on: the slot's own, a sibling of
    /// the host's runner. The host owns it and shuts it down when the slot
    /// closes or the host shuts down.
    public nonisolated let runner: AgentCoreSessionRunner
    /// Runs once when ``closeRequested`` becomes `true`: the window that
    /// hosts the session closes it (``ZenWorkspaceWindow/closeSession(_:)``).
    @ObservationIgnored var closeRequestHandler: (@MainActor (ZenWindowSession) -> Void)?

    // MARK: Observable state

    /// The epoch of the incarnation the window shows; `nil` before its first
    /// snapshot. It changes with a new or loaded session.
    public internal(set) var epoch: UInt64?
    /// The closed rows of the transcript (see ``ZenTranscriptProjection``),
    /// reassigned only when a row changes; the block still streaming is not
    /// here.
    public internal(set) var transcript: [ZenTranscriptItem] = []
    /// The reasoning of the block still streaming; empty when none.
    public internal(set) var liveThought = ""
    /// The assistant content of the block still streaming; empty when none.
    public internal(set) var liveAssistantText = ""
    /// The turn the block still streaming belongs to; `nil` when nothing
    /// streams.
    public internal(set) var liveTurnID: Int?
    /// The id of the block still streaming, unique across blocks and
    /// sessions (``ZenTranscriptProjection/liveBlockID(for:)``); `nil` when
    /// nothing streams.
    public internal(set) var liveBlockID: String?
    /// The latest sub-agent overview.
    public internal(set) var subAgents = ChatSubAgentOverview(snapshots: [])
    /// The oldest interaction the session waits for.
    public internal(set) var pendingRequest: ChatPendingRequest?
    /// The point of the window from which the operator launched the line
    /// that asked for ``pendingRequest`` (``run(_:menuAnchor:)``), where its
    /// menus open; `nil` when they open over the composer: a line typed or
    /// launched elsewhere, a request no line of the window asked for, no
    /// request. Assigned with ``pendingRequest``, in the same turn of the
    /// main actor: a new request takes the anchor of the latest line
    /// launched with one that still runs, else `nil`, and keeps it for as
    /// long as it waits.
    public internal(set) var pendingRequestAnchor: ZenMenuAnchor?
    /// The question a stop asks during a turn (``stop()``), while it is on
    /// screen; `nil` otherwise. Meanwhile the turn goes on and the window
    /// presents no other request (``presentedRequest``).
    public internal(set) var stopQuestion: ZenStopQuestion?
    /// A line runs that is not beside another one: a turn, or a command,
    /// possibly waiting for an answer.
    public internal(set) var isBusy = false
    /// A turn is generating.
    public internal(set) var isGenerating = false
    /// The prompts waiting for the running line to end, oldest first.
    public internal(set) var queuedLines: [ZenQueuedLine] = []
    /// The status bar.
    public internal(set) var status: ZenWindowStatus
    /// What the welcome view shows about the next turn, as the terminal's
    /// startup summary (agent, active tools, active skills), read with the
    /// status bar; `nil` until it is first read.
    public internal(set) var startupSummary: ZenStartupSummary?
    /// The session's title: the saved name, else one derived from the first
    /// prompt the operator typed in the session
    /// (``ZenTranscriptProjection/title(fromPrompt:limit:)``), else `nil`.
    public internal(set) var sessionTitle: String?
    /// The name of the saved session the session was saved to or loaded from.
    public internal(set) var currentSavedSessionName: String?
    /// The name of the saved session the sidebar loads
    /// (``loadSavedSession(named:)``), while the conversation shows a loading
    /// indicator in its place; `nil` otherwise. Set when the
    /// load starts (not when it is refused), and cleared once the window
    /// applied the snapshot that shows how the load ended (the restored
    /// conversation, or its failure), when the window follows another
    /// session, or when it closes. A `/sessions load` line does not set it.
    /// Transient state of the window: never saved.
    public internal(set) var loadingSavedSessionName: String?
    /// The step of the sidebar load ``loadingSavedSessionName`` names, which
    /// the loading indicator shows: ``ZenSavedSessionLoadStep/reading`` when
    /// the load starts, then the steps of the slot's hooks, only forward;
    /// `nil` whenever ``loadingSavedSessionName`` is. Transient state of the
    /// window: never saved.
    public internal(set) var loadingSavedSessionStep: ZenSavedSessionLoadStep?
    /// What `/exit` asks while sessions this one opened are still open or
    /// opening (``answerClose(_:with:)``); `nil` otherwise. Meanwhile no line
    /// starts.
    public internal(set) var closeQuestion: ZenCloseQuestion?
    /// `/exit` ran: the session should close (call ``close()``). When it
    /// becomes `true`, ``closeRequestHandler`` runs.
    public internal(set) var closeRequested = false {
        didSet {
            if closeRequested, !oldValue {
                closeRequestHandler?(self)
            }
        }
    }
    /// ``close()`` ran, or the runtime shut down.
    public internal(set) var isClosed = false
    /// The facts that decide which commands the operator sees.
    public internal(set) var commandContext: ChatCommandContext = []
    /// The commands the operator sees now, in display order.
    public internal(set) var commandDescriptors: [ChatCommandDescriptor] = ZenAppCommands.visibleDescriptors(in: [])
    /// The model of the session can call the `sessions.*` tools, so the session
    /// can guide the others (``sessionToolsDidChange(to:)``).
    public internal(set) var hasSessionTools = false
    /// What guides this session; `nil` when none does. Set by the guide itself.
    weak var guidedBy: ZenSessionGuide?
    /// The session that guides this one with the `sessions.*` tools; `nil` when
    /// none does.
    public var guidingSession: ZenWindowSession? {
        guidedBy?.session
    }
    /// The text of the input field.
    public var draft = ""
    /// The file artifacts of the transcript's `.fileArtifacts` rows, grouped
    /// by artifact turn (``ZenArtifactTurnGroup/groups(in:readIDs:)``), for the
    /// artifacts sidebar; reassigned only when they change.
    public internal(set) var fileArtifacts: [ZenArtifactTurnGroup] = []
    /// The ids of the artifact entries whose card the operator opened
    /// (``markArtifactRead(id:)``), applied to ``fileArtifacts`` each time
    /// they are rebuilt (``ZenArtifactEntry/readed``). Transient state of the
    /// window: never saved, and emptied with a new or loaded session.
    @ObservationIgnored var readArtifactIDs: Set<String> = []
    /// The sidebar on the right of the window shows. Transient state of the
    /// window: never saved, kept across new and loaded sessions, and changed
    /// only by the operator (``toggleArtifactsSidebar()``,
    /// ``toggleMemorySidebar()``, ``toggleTasksSidebar()``, `/artifacts`,
    /// `/memory`, `/tasks`, the sidebar).
    public var isSidebarPresented = false {
        didSet { markTaskChangesSeenIfShown() }
    }
    /// What the sidebar shows, or showed last while it is hidden (so its
    /// closing shows the content that was there). Transient state of the
    /// window, as ``isSidebarPresented``.
    public internal(set) var sidebarContent: ZenWindowSidebar = .artifacts {
        didSet { markTaskChangesSeenIfShown() }
    }
    /// The artifacts sidebar shows: the sidebar shows, with the artifacts.
    /// Setting it shows the artifacts, or hides the sidebar when it shows
    /// them.
    public var isArtifactsSidebarPresented: Bool {
        get { isSidebarPresented && sidebarContent == .artifacts }
        set { setSidebar(.artifacts, presented: newValue) }
    }
    /// The memory sidebar shows: the sidebar shows, with the project memory
    /// of the session's agent (``memorySidebar``). Setting it shows the
    /// memory, or hides the sidebar when it shows the memory.
    public var isMemorySidebarPresented: Bool {
        get { isSidebarPresented && sidebarContent == .memory }
        set { setSidebar(.memory, presented: newValue) }
    }
    /// The tasks sidebar shows: the sidebar shows, with the task graph of the
    /// session (``taskGraph``). Setting it shows the tasks, or hides the
    /// sidebar when it shows them.
    public var isTasksSidebarPresented: Bool {
        get { isSidebarPresented && sidebarContent == .tasks }
        set { setSidebar(.tasks, presented: newValue) }
    }
    /// The task graph of the session, as the latest snapshot of its reducer
    /// holds it (``ChatSessionSnapshot/taskGraph``), for the tasks sidebar;
    /// `nil` when the session has none. Assigned only when it changes.
    public internal(set) var taskGraph: ChatTaskGraphOverview?
    /// The changes made to ``taskGraph`` that the operator did not see yet,
    /// for the badge of the toolbar's Tasks button. Zero while the sidebar
    /// shows the tasks.
    public internal(set) var taskChangeCount = 0
    /// The memory sidebar's entries and writes: one for the window's slot,
    /// whose current incarnation gives it the session's browser.
    public let memorySidebar: ZenMemorySidebarModel
    /// The tab the window shows. Transient state of the window: never saved,
    /// back to ``ZenWindowTab/chat`` with a new or loaded session and with a
    /// command the operator launches, and otherwise changed only by the
    /// operator (``selectTab(_:)``, ``openSubAgentTab(_:)``,
    /// ``closeSubAgentTab(_:)``).
    public internal(set) var selectedTab: ZenWindowTab = .chat
    /// The models of the open sub-agent tabs, in the order the operator
    /// opened them.
    public internal(set) var subAgentTabs: [ZenSubAgentTranscriptModel] = []
    /// The shared-chat messages of the current session and what the operator
    /// read of them. Changed by the room's messages and by the operator alone
    /// (``toggleSharedChatReader()``, ``navigateSharedChat(_:)``).
    public internal(set) var sharedChat = ZenSharedChatReader()
    /// Whether the shared-chat reader is open, ``sharedChat``'s
    /// ``ZenSharedChatReader/isReaderOpen`` observed on its own: assigned
    /// only when it changes, so a view that needs just this bit (the menu) is
    /// not invalidated by every room message.
    public internal(set) var isSharedChatReaderOpen = false
    /// The shared-chat messages the operator did not read yet, ``sharedChat``'s
    /// ``ZenSharedChatReader/unreadCount`` observed on its own, the number on
    /// the toolbar's Chat button: assigned only when it changes, so the
    /// button is not invalidated by a message that leaves it as it is (one
    /// from the operator, or one that arrives while the reader is open on the
    /// newest), and it counts also with the reader closed and from a
    /// sub-agent tab.
    public internal(set) var sharedChatUnreadCount = 0
    /// The active participants of the current session's room by id, the
    /// operator included, for the route labels of the reader.
    public internal(set) var sharedChatParticipants: [String: AgentSharedChat.Participant] = [:]
    /// The live `@mentions` the composer offers: `@coordinator`, `@all`, then
    /// one per active agent, from one roster snapshot
    /// (``refreshMentionSuggestions()``).
    public internal(set) var mentionSuggestions: [SharedChatMentionParser.Suggestion] =
        ZenWindowSession.emptyMentionSuggestions

    /// The latest snapshot of the current incarnation's reducer. Not
    /// observed: a view observes the properties derived from it.
    @ObservationIgnored public internal(set) var snapshot: ChatSessionSnapshot?

    /// Whether the sidebar's session operations are currently admitted.
    public var canManageSessions: Bool {
        !isClosed && !isLineRunningOrWaiting && !isDrivenFromTelegram
    }

    /// Whether the composer can pick or drop attachments. Prompts still queue
    /// while a line runs; attachments deliberately do not.
    public var canAttachFiles: Bool {
        !isClosed && !isLineRunning && !isDrivenFromTelegram
    }

    /// The tabs of the window: ``ZenWindowTab/chat``, then the open sub-agent
    /// tabs, in the order they were opened.
    public var tabs: [ZenWindowTab] {
        ZenWindowTab.tabs(subAgentIDs: subAgentTabs.map(\.agentID))
    }

    /// What voice mode does now, app-wide (``ZenAppRuntime/voiceState``):
    /// every session shows it, the active one or not.
    public var voiceState: VoiceModeSessionState {
        runtime?.voiceState ?? .off
    }

    /// Voice mode follows this session (``ZenAppRuntime/activeVoiceWindowID``).
    public var isVoiceWindow: Bool {
        runtime?.activeVoiceWindowID == id
    }

    // MARK: Composition

    @ObservationIgnored let sessionHost: ChatSessionHost
    @ObservationIgnored weak var runtime: ZenAppRuntime?
    @ObservationIgnored let hooks: ZenWindowHooks
    @ObservationIgnored let presenter: ZenWindowPresenter
    /// The other sessions as this one guides them.
    @ObservationIgnored let guide: ZenSessionGuide
    /// The prompts the turn step hides, for the projection.
    @ObservationIgnored let hiddenPrompts = ZenHiddenPromptMailbox()
    /// The incarnation the window follows.
    @ObservationIgnored var current: ChatSessionIncarnation
    /// The observation of the current session's shared-chat room.
    @ObservationIgnored let sharedChatObservation: ZenSharedChatObservation
    /// The window as the host of the app's voice session.
    @ObservationIgnored let voiceHost: ZenWindowVoiceHost

    // MARK: Telegram

    /// Telegram drives the window's slot: the window is dormant. Read from the
    /// host after each `/telegram on` and `/telegram off`, the only lines that
    /// change it. Views read it to disable operations that would be refused.
    var isDrivenFromTelegram = false
    /// The prompt of the turn from Telegram that `/telegram off` adopted,
    /// while it is still reserved: the window treats the turn as its line
    /// meanwhile (``watchAdoptedTelegramTurn(_:)``). Observed: it enters
    /// ``isLineRunning``, which the controls that launch a command read
    /// (``refusesNow(_:)``), and nothing else changes when the adopted turn
    /// ends. It is written only when the turn is adopted, when it ends
    /// (``adoptedTelegramTurnDidEnd(_:)``), and when the window closes, never
    /// while it streams, so observing it costs no extra updates.
    var adoptedTelegramPromptID: UUID?
    /// Follows ``adoptedTelegramPromptID`` until its reservation is released.
    @ObservationIgnored var adoptedTelegramTurnTask: Task<Void, Never>?

    // MARK: State shared with the extensions

    @ObservationIgnored var projection = ZenTranscriptProjection()
    @ObservationIgnored var history = ZenPromptHistory()
    @ObservationIgnored var lineTask: Task<Void, Never>?
    /// The stop of the exclusive line that runs, `nil` between lines; a new
    /// one for every line.
    @ObservationIgnored var lineStop: ZenLineStop?
    /// The startup offer of the open tasks runs
    /// (``startResumableTaskGraphOffer()``).
    @ObservationIgnored var isOfferingTaskGraphs = false
    /// The lines that run, and who opened the requests that wait.
    @ObservationIgnored var lines = ZenRunningLines()
    /// The requests by voice that wait and whose turn takes no staged
    /// attachment: some were added after them.
    @ObservationIgnored var requestsWithoutAttachments: Set<UUID> = []
    /// `/exit` was answered with a close, which may still close the sessions
    /// this one opened before ``closeRequested``.
    @ObservationIgnored var isLeaving = false
    /// The stop asked during a turn while it is being decided or its question
    /// is on screen; `nil` otherwise. Another stop waits for it.
    @ObservationIgnored var stopRequest: ZenStopRequest?
    /// The latest step of a stop, so it can be awaited and cancelled.
    @ObservationIgnored var stopTask: Task<Void, Never>?
    @ObservationIgnored var besideTasks: [UUID: Task<Void, Never>] = [:]
    /// The lines launched with a menu anchor that still run, oldest first,
    /// each with a token of its own: two may overlap (an exclusive line that
    /// ends and a command beside it), and the end of one keeps the other's.
    @ObservationIgnored var runningMenuAnchors: [(token: UUID, anchor: ZenMenuAnchor)] = []
    @ObservationIgnored var incarnationTask: Task<Void, Never>?
    @ObservationIgnored var snapshotTask: Task<Void, Never>?
    @ObservationIgnored var gitTask: Task<Void, Never>?
    @ObservationIgnored var gitRefreshPending = false
    @ObservationIgnored var statusTask: Task<Void, Never>?
    /// The latest toggle of the access mode; each one waits for the one
    /// before it, so they reach the runner in order.
    @ObservationIgnored var accessModeToggle: Task<Void, Never>?
    /// The model, thinking level, agent, or command context of the next turn
    /// may have changed since they were read.
    @ObservationIgnored var statusFactsAreStale = true
    /// The latest read of the status facts; an older read that ends later is
    /// dropped.
    @ObservationIgnored var statusFactsGeneration = 0
    /// The context window the latest snapshot reported; `nil` until a turn
    /// reports one.
    @ObservationIgnored var lastSnapshotContextWindow: DirectAgentContextWindowStatus?
    /// The context window the settings configure for the model of the next
    /// turn, as the latest read of the status facts found it.
    @ObservationIgnored var configuredContextWindow: DirectAgentContextWindowStatus?
    /// The publication of the sub-agent overview while it shows a sub-agent
    /// at work, with a token of its own; `nil` while it shows none (see
    /// ``followPendingSubAgentsIfNeeded()``).
    @ObservationIgnored var pendingSubAgentsFollow: (token: UUID, task: Task<Void, Never>)?
    /// How often ``pendingSubAgentsFollow`` publishes the overview: as often
    /// as the controller's refresh during an `agent.*` call. A test shortens
    /// it.
    @ObservationIgnored var pendingSubAgentsInterval: Duration = .seconds(2)
    /// The readable mention handles of ``mentionSuggestions`` (handle →
    /// participant id), for the parser.
    @ObservationIgnored var mentionHandles: [String: String] = [:]
    /// The latest read of the room's roster; an older read that ends later
    /// is dropped, and so is one of a room the window left.
    @ObservationIgnored var rosterGeneration = 0
    @ObservationIgnored var rosterTask: Task<Void, Never>?
    /// The window's claims of an auto-trigger (`.started`) on the chain of the
    /// busy declarations, from the moment each is enqueued until the window
    /// decided what to do with its result. Only the declarations count them
    /// as busy (``isSharedChatConsumerBusy``). A counter rather than a flag,
    /// so the claim of a retired observation that is still on its way and
    /// the claim of its replacement never clear each other. Changed only by
    /// ``beginSharedChatClaim()`` and ``endSharedChatClaim()``.
    @ObservationIgnored var sharedChatClaimsInFlight = 0
    /// The mentions being sent.
    @ObservationIgnored var mentionTasks: [UUID: Task<Void, Never>] = [:]
    /// The sidebar load ``loadingSavedSessionName`` belongs to; a later load
    /// replaces it.
    @ObservationIgnored var savedSessionLoadGeneration = 0
    /// The last log entry of the slot's reducer when the sidebar load ended:
    /// ``loadingSavedSessionName`` clears once an applied snapshot of
    /// ``current`` reaches it. `nil` while the load runs and once cleared.
    @ObservationIgnored var savedSessionLoadAnchor: ZenWindowSteps.Anchor?

    init(
        id: UUID,
        workspace: URL,
        runtime: ZenAppRuntime,
        hooks: ZenWindowHooks,
        presenter: ZenWindowPresenter,
        guide: ZenSessionGuide,
        incarnation: ChatSessionIncarnation,
        runner: AgentCoreSessionRunner
    ) {
        self.id = id
        self.workspace = workspace
        self.slotID = incarnation.slotID
        self.runner = runner
        self.sessionHost = runtime.sessionHost
        self.runtime = runtime
        self.hooks = hooks
        self.presenter = presenter
        self.guide = guide
        self.current = incarnation
        self.status = ZenWindowStatus(workspace: workspace)
        self.sharedChatObservation = ZenSharedChatObservation(environment: .runner(runner))
        self.voiceHost = ZenWindowVoiceHost(windowID: id, voice: runtime.voice)
        let sessionHost = runtime.sessionHost
        let slotID = incarnation.slotID
        self.memorySidebar = ZenMemorySidebarModel(browser: {
            await sessionHost.incarnation(in: slotID)?.controller.memoryBrowser()
        })
        voiceHost.window.set(self)
        guide.session = self
    }
}
