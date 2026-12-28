//
//  ZenMenuCommands.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The menu bar of the app: New Session, Close Session and Save Session in
//  the File menu, and the Session menu, acting on the session of the key
//  window; its Show/Hide Chat Reader item (⌃Y) opens and closes the
//  shared-chat reader, its Full Access item (⌃G) switches the app's access
//  mode, and its Voice Mode and Pause/Resume Voice items run `/voice`.
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenCODECore

/// The menu bar commands. They act on the session the key window publishes
/// (``FocusedValues/zenWindowSession``) and are disabled without one, except
/// the items that act on the window itself
/// (``FocusedValues/zenWorkspaceWindow``).
///
/// Show/Hide Chat Reader (⌃Y) is titled after what a click does
/// (``ZenSharedChatPanelLogic/menuTitle(isReaderOpen:selectedTab:)``). As a
/// menu key equivalent, ⌃Y reaches it before the focused composer, whose text
/// view would read it as the emacs yank.
///
/// Full Access (⌃G) is checked while the app's runners run `local.exec` and
/// the destructive tools without asking (``ZenWindowSession/isFullAccess``);
/// it switches the mode on the runner of every session, as the terminal's
/// Ctrl+G, also while a turn generates. As a menu key equivalent, ⌃G reaches
/// it before the focused composer's text view, like ⌃Y.
///
/// Voice Mode is checked while the app's voice mode is on
/// (``ZenWindowSession/voiceState``, one for every session) and runs
/// `/voice on` or `/voice off`; Pause Voice / Resume Voice, titled after
/// what a click does and enabled only while voice mode is on, runs
/// `/voice pause` or `/voice resume`. Like the items below them they run
/// the command in the key window, with its conversation selected first
/// (``ZenWindowSession/run(_:)``), and have no shortcut. Tasks, below, runs no
/// command: it shows or hides the tasks sidebar of the key window
/// (``ZenWindowSession/toggleTasksSidebar()``). Both voice items are disabled
/// while Live keeps the voice from the session on screen
/// (``ZenWorkspaceWindow/isVoiceHeldByLive``).
///
/// The File menu has no New Window item: the app has one window, which works
/// on several projects, added by its Add Project button
/// (``ZenFolderPanel/addProject(to:)``). New Session and New Session with
/// Worktree need the folder they open in
/// (``ZenWorkspaceWindow/newSessionWorkspace``). File > Close Session
/// runs `/exit` in the session the key window shows, as if it were typed, so
/// it is refused while a turn runs; it has no shortcut, ⌘W stays the system's
/// Close Window. With Live on screen the commands act on it, so Close Session
/// stops it, and Agents, Models, Tools, and Tasks, which Live does not have,
/// are disabled.
///
/// The commands exist before the window, so they give the launcher the action
/// that opens it (``ZenAppLauncher/showWindow``).
struct ZenMenuCommands: Commands {
    let launcher: ZenAppLauncher

    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.zenWindowSession) private var session
    @FocusedValue(\.zenWorkspaceWindow) private var workspaceWindow
    @FocusedValue(\.zenTranscriptSearchAction) private var transcriptSearch

    var body: some Commands {
        let _ = installShowWindow()
        // Replaces, hence removes, any item the system adds for a new window.
        CommandGroup(replacing: .newItem) {
            Button("New Session") {
                guard let workspaceWindow, !workspaceWindow.isClosed else { return }
                Task { await workspaceWindow.openNewSession() }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(workspaceWindow?.isClosed != false || workspaceWindow?.newSessionWorkspace == nil)

            Button("New Session with Worktree") {
                workspaceWindow?.requestWorktreeSession()
            }
            .disabled(workspaceWindow?.isClosed != false || workspaceWindow?.newSessionWorkspace == nil)

            Button("Close Session") {
                session?.run(ZenAppCommands.exit.command)
            }
            .disabled(session == nil)
        }

        CommandGroup(after: .textEditing) {
            Button("Find in Transcript…") {
                transcriptSearch?.present()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(transcriptSearch == nil)
        }

        CommandGroup(replacing: .saveItem) {
            Button("Save Session") {
                session?.saveSession()
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(session?.canManageSessions != true)
        }

        CommandMenu("Session") {
            let isLiveOrMissing = session?.isLive != false
            // Live keeps the voice: `/voice` elsewhere would only be refused.
            let lacksVoice = session == nil || workspaceWindow?.isVoiceHeldByLive == true
            Button("Stop") {
                session?.stop()
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(session == nil)

            Divider()

            Button(ZenSharedChatPanelLogic.menuTitle(
                isReaderOpen: session?.isSharedChatReaderOpen == true,
                selectedTab: session?.selectedTab ?? .chat
            )) {
                session?.toggleSharedChatReader()
            }
            .keyboardShortcut("y", modifiers: .control)
            .disabled(session == nil)

            Divider()

            Toggle("Full Access", isOn: Binding(
                get: { session?.isFullAccess == true },
                set: { _ in session?.toggleFullAccess() }
            ))
            .keyboardShortcut("g", modifiers: .control)
            .disabled(session == nil)

            Divider()

            Toggle("Voice Mode", isOn: Binding(
                get: { session?.voiceState.isOn == true },
                set: { isOn in
                    session?.run(isOn ? ZenSessionCommand.voiceOn : ZenSessionCommand.voiceOff)
                }
            ))
            .disabled(lacksVoice)

            Button(session?.voiceState.isPaused == true ? "Resume Voice" : "Pause Voice") {
                guard let session else { return }
                session.run(
                    session.voiceState.isPaused ? ZenSessionCommand.voiceResume : ZenSessionCommand.voicePause
                )
            }
            .disabled(lacksVoice || session?.voiceState.isOn != true)

            Divider()

            Group {
                Button("Agents…") { session?.run(ZenSessionCommand.agents) }
                    .disabled(isLiveOrMissing)

                Divider()

                Button("Models…") { session?.run(ZenSessionCommand.models) }
                    .disabled(isLiveOrMissing)
                Button("Thinking…") { session?.run(ZenSessionCommand.thinking) }

                Divider()

                Button("Tools…") { session?.run(ZenSessionCommand.tools) }
                    .disabled(isLiveOrMissing)
                Button("Skills…") { session?.run(ZenSessionCommand.skills) }

                Divider()

                Button("Tasks") { session?.toggleTasksSidebar() }
                    .disabled(isLiveOrMissing)
                Button("Changes") { session?.run(ZenSessionCommand.changes) }
                Button("Undo Changes") { session?.run(ZenSessionCommand.undo) }

                Divider()

                Button("Help") { session?.run(ZenSessionCommand.help) }
            }
            .disabled(session == nil)
        }
    }

    private func installShowWindow() {
        let open = openWindow
        launcher.showWindow = { open(id: ZenWindowScene.id) }
    }
}
