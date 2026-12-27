//
//  ZenWindowToolbar.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The glass toolbar of a window: one group with the agent, the model, and the
//  thinking level as icons, then the session's capabilities and work (tools,
//  skills, tasks, changes), and, after a spacer, a group of its own with the
//  Chat button (the shared-chat reader, badged with the number of messages not
//  read yet), the Memory button (the memory sidebar, without a badge), and,
//  always last, the artifacts sidebar toggle, badged with the number of
//  artifact entries not opened yet.
//  The status bar shows the agent's name, the model, and the level. Every
//  other item runs a slash command; the menus a command needs arrive as
//  pending requests and open in a popover under the button that launched
//  it, or over the composer when the command came from elsewhere (the
//  Changes menu, the overflow menu of the toolbar). While a line runs, the
//  buttons whose command the window would refuse then, and the Changes menu
//  when it would refuse all its items, show disabled
//  (`ZenWindowSession.refusesNow(_:)`); Tasks, Chat, Memory, and Artifacts,
//  which act during a line, stay enabled. Live leaves out the agent, the
//  model, the tools, and the tasks.
//

import AppKit
import Foundation
import SwiftUI
import ZenAppControls
import ZenAppSession
import ZenCODECore

/// The commands of the toolbar and of the Session menu.
enum ZenSessionCommand {
    static let models = "/models"
    static let thinking = "/think"
    static let agents = "/agents"
    static let tools = "/tools"
    static let skills = "/skills"
    static let tasks = "/tasks"
    static let changes = "/changes"
    static let changesDiff = "/changes diff"
    static let undo = "/undo"
    static let review = "/review"
    static let help = "/help"
    static let voiceOn = "/voice on"
    static let voiceOff = "/voice off"
    static let voicePause = "/voice pause"
    static let voiceResume = "/voice resume"
}

/// The toolbar items of a window. The labels that show the status read it in
/// their own bodies. One group holds the agent, model, and thinking buttons as
/// icons only, followed by the tools, skills, tasks, and changes. After its
/// own spacer, a second group holds the Chat button, which shows and hides the
/// shared-chat reader, the Memory button, which shows and hides the memory
/// sidebar, and the artifacts sidebar toggle, which is always the trailing
/// item; Chat and Artifacts are badged with their unread count, and the three
/// share one glass capsule. The buttons that run a command present its menus
/// under themselves (``ZenToolbarCommandButton``), and show disabled while the
/// window would refuse their command; the Changes menu does while it would
/// refuse all its items (``ZenToolbarChangesAvailability``). Modifiers of
/// their own read that state, not the toolbar's body.
///
/// The Live session has no button of what it chooses or runs elsewhere: the
/// agent is always the Assistant, with tools of its own, the model is chosen
/// in the sidebar (``ZenLiveSidebarRow``), and the tasks are those of the
/// sessions it guides.
struct ZenWindowToolbar: ToolbarContent {
    let session: ZenWindowSession

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if !session.isLive {
                ZenToolbarCommandButton(session: session, command: ZenSessionCommand.agents) {
                    ZenAgentToolbarLabel(session: session)
                }
                .help("Choose the agent (/agents)")

                ZenToolbarCommandButton(session: session, command: ZenSessionCommand.models) {
                    ZenModelToolbarLabel(session: session)
                }
                .help("Choose the model (/models)")
            }

            ZenToolbarCommandButton(session: session, command: ZenSessionCommand.thinking) {
                ZenThinkingToolbarLabel(session: session)
            }

            if !session.isLive {
                ZenToolbarCommandButton(session: session, command: ZenSessionCommand.tools) {
                    Label("Tools", systemImage: "wrench.and.screwdriver")
                }
                .help("Tools (/tools)")
            }

            ZenToolbarCommandButton(session: session, command: ZenSessionCommand.skills) {
                Label("Skills", systemImage: "sparkles")
            }
            .help("Skills (/skills)")

            if !session.isLive {
                ZenToolbarCommandButton(session: session, command: ZenSessionCommand.tasks) {
                    Label("Tasks", systemImage: "checklist")
                }
                .help("Tasks (/tasks)")
            }

            Menu {
                ZenChangesMenuItems(session: session)
            } label: {
                Label("Changes", systemImage: "plusminus")
            }
            .modifier(ZenToolbarChangesAvailability(session: session))
            .help("Changes (/changes)")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            ZenChatToolbarButton(session: session)

            ZenMemoryToolbarButton(session: session)

            ZenArtifactsToolbarButton(session: session)
        }
    }

    /// The model's display name, or "Model" without one.
    static func modelTitle(_ modelID: String?) -> String {
        guard let modelID, !modelID.isEmpty else { return "Model" }
        return ZenStatusFormatting.modelDisplayName(modelID)
    }

    static func thinkingHelp(_ status: ZenWindowStatus) -> String {
        guard let thinking = status.thinking else { return "Choose the thinking level (/think)" }
        return "Thinking: \(thinking.displayTitle) (/think)"
    }
}

/// A toolbar button that runs `command` and presents the menus the command
/// asks for in a popover under itself, its arrow pointing to it
/// (``ZenToolbarMenuPopover``). Its body reads no state of the session: the
/// label reads its own, and so does the modifier that disables the button
/// while the window would refuse `command` (``ZenToolbarCommandAvailability``).
///
/// A button that is not in a window at the click (the toolbar moved it to
/// its overflow menu, which sent the action) could not show the popover, so
/// the command runs without an anchor and its menus open over the composer;
/// so does a click the probe cannot tell about.
private struct ZenToolbarCommandButton<ButtonLabel: View>: View {
    let session: ZenWindowSession
    let command: String
    let label: ButtonLabel

    /// Tells, at the click, whether the label is in a window.
    @State private var probe = ZenToolbarButtonProbe()

    init(session: ZenWindowSession, command: String, @ViewBuilder label: () -> ButtonLabel) {
        self.session = session
        self.command = command
        self.label = label()
    }

    var body: some View {
        let anchor = ZenMenuAnchor(id: command)
        let probe = probe
        Button {
            session.run(command, menuAnchor: probe.isInWindow ? anchor : nil)
        } label: {
            label
                .background(ZenToolbarButtonProbeView(probe: probe))
        }
        // The order matters: `.disabled` reaches, through the environment
        // (`isEnabled`), the content of a popover presented from the view it
        // is applied to. The menu of `/models` opens while `/models` runs,
        // that is, with this button disabled, and its popover must stay
        // interactive: so the availability goes first, innermost, around the
        // button alone, and the popover is presented from the view outside it.
        .modifier(ZenToolbarCommandAvailability(session: session, command: command))
        .modifier(ZenToolbarMenuPopover(session: session, anchor: anchor))
    }
}

/// Disables what it modifies while the window would refuse `command`: a
/// command that does not run while a prompt is running, with a line running
/// (`ZenWindowSession.refusesNow(_:)`). The button is enabled again when the
/// line ends. A modifier of its own, so the state it reads (the line, the
/// queue, the command context) is read by its body alone, not by the
/// toolbar's. The window's refusal is unchanged: it only shows beforehand.
private struct ZenToolbarCommandAvailability: ViewModifier {
    let session: ZenWindowSession
    let command: String

    func body(content: Content) -> some View {
        content.disabled(session.refusesNow(command))
    }
}

/// Disables the Changes menu while the window would refuse every one of its
/// items (the commands of ``ZenChangesMenuItems``), that is, while a line runs:
/// none of them runs then. The menu is enabled again when the line ends. A
/// modifier of its own, like ``ZenToolbarCommandAvailability``; the items, and
/// the Session menu that shares them, are left as they are.
private struct ZenToolbarChangesAvailability: ViewModifier {
    let session: ZenWindowSession

    private static let commands = [
        ZenSessionCommand.changes,
        ZenSessionCommand.changesDiff,
        ZenSessionCommand.undo,
        ZenSessionCommand.review,
    ]

    func body(content: Content) -> some View {
        content.disabled(Self.commands.allSatisfy { session.refusesNow($0) })
    }
}

/// The menu popover of a toolbar button: the session's pending menu, under
/// the button and its arrow pointing to it, while the conversation is
/// selected and the menu's command was launched from the button (`anchor`,
/// ``ZenWindowTabBarLogic/menuPopoverRequest(_:selectedTab:anchor:presenter:)``).
/// A modifier of its own, so the request, its anchor, and the tab are read
/// by its body alone, not by the toolbar's.
private struct ZenToolbarMenuPopover: ViewModifier {
    let session: ZenWindowSession
    let anchor: ZenMenuAnchor

    func body(content: Content) -> some View {
        content
            .zenPendingMenuPopover(
                ZenWindowTabBarLogic.menuPopoverRequest(
                    session.presentedRequest,
                    selectedTab: session.selectedTab,
                    anchor: session.pendingRequestAnchor,
                    presenter: anchor
                ),
                arrowEdge: .bottom
            ) { requestID, answer in
                session.answer(requestID, with: answer)
            }
    }
}

/// Whether a toolbar button's label is in a window, read at the click; `false`
/// when no view of it was made or none is left.
///
/// The toolbar makes more than one view for a label over time (one more
/// while the button is in the overflow menu, a new one when the button is
/// back), and an older one can be updated after a newer one was made. The
/// probe keeps them all, weakly: the label is in a window when any of them
/// is.
@MainActor
private final class ZenToolbarButtonProbe {
    private let views = NSHashTable<NSView>.weakObjects()

    var isInWindow: Bool {
        views.allObjects.contains { $0.window != nil }
    }

    func add(_ view: NSView) {
        views.add(view)
    }
}

/// The view of a ``ZenToolbarButtonProbe``, in the background of the label.
/// It draws nothing and takes no clicks.
private struct ZenToolbarButtonProbeView: NSViewRepresentable {
    let probe: ZenToolbarButtonProbe

    func makeNSView(context: Context) -> ZenToolbarButtonProbeNSView {
        let view = ZenToolbarButtonProbeNSView()
        probe.add(view)
        return view
    }

    func updateNSView(_ view: ZenToolbarButtonProbeNSView, context: Context) {
        probe.add(view)
    }
}

/// The view of ``ZenToolbarButtonProbeView``.
private final class ZenToolbarButtonProbeNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// The label of the model button: the `cpu` icon only. The model's display
/// name stays its title, for accessibility, but does not show. It reads the
/// status in its own body.
struct ZenModelToolbarLabel: View {
    let session: ZenWindowSession

    var body: some View {
        Label(ZenWindowToolbar.modelTitle(session.status.modelID), systemImage: "cpu")
            .labelStyle(.iconOnly)
    }
}

/// The label of the thinking button: the `brain` icon only, with the current
/// level as its help. It reads the status in its own body.
struct ZenThinkingToolbarLabel: View {
    let session: ZenWindowSession

    var body: some View {
        Label("Thinking", systemImage: "brain")
            .labelStyle(.iconOnly)
            .help(ZenWindowToolbar.thinkingHelp(session.status))
    }
}

/// The label of the agent button: the `person.crop.circle` icon only. The
/// agent's name stays its title, for accessibility, but does not show; the
/// status bar shows it. It reads the status in its own body.
struct ZenAgentToolbarLabel: View {
    let session: ZenWindowSession

    var body: some View {
        Label(session.status.agentName ?? "Agent", systemImage: "person.crop.circle")
            .labelStyle(.iconOnly)
    }
}

/// The items of the Changes menu, shared by the toolbar and the Session menu.
/// Every item runs its slash command.
struct ZenChangesMenuItems: View {
    let session: ZenWindowSession?

    var body: some View {
        Button("Show Changes") { session?.run(ZenSessionCommand.changes) }
        Button("Show Changes with Diff") { session?.run(ZenSessionCommand.changesDiff) }
        Divider()
        Button("Undo Changes") { session?.run(ZenSessionCommand.undo) }
        Divider()
        Button("Review Changes") { session?.run(ZenSessionCommand.review) }
    }
}
