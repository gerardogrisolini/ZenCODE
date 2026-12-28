//
//  ZenTasksSidebar.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 28/12/26.
//
//  The tasks sidebar of a window, on the right like the artifacts one: the
//  task graph of the session, and the toolbar button that shows and hides it,
//  with the number of changes not seen yet as its badge (the toolbar's, in
//  ZenToolbarBadge.swift).
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTheme
import ZenAppTranscript
import ZenCODECore

/// The task graph of a window's session (``ZenWindowSession/taskGraph``) on its
/// card, significant or not. It reads the graph in its own body, so it updates
/// live without running the conversation's body.
struct ZenTasksSidebar: View {
    let session: ZenWindowSession

    @Environment(\.zenPalette) private var palette

    var body: some View {
        if let overview = session.taskGraph {
            ScrollView {
                ZenTaskGraphCard(overview: overview)
                    .padding(12)
            }
        } else {
            Text("No tasks in this session.")
                .font(ZenFonts.text)
                .foregroundStyle(palette.systemMessage)
                .multilineTextAlignment(.center)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// What the toolbar's Tasks button says about the changes not seen yet, apart
/// from the view: the badge and the accessibility value are the toolbar's
/// (``ZenToolbarBadgeLogic``); the help is the sidebar's.
enum ZenTasksToolbarLogic {
    /// The help of the button: what a click does, then how many changes are
    /// unread, when some are.
    static func help(isPresented: Bool, unreadCount: Int) -> String {
        let action = isPresented
            ? "Hide the tasks sidebar (/tasks)"
            : "Show the tasks sidebar (/tasks)"
        return ZenToolbarBadgeLogic.help(action: action, unreadCount: unreadCount)
    }
}

/// The toolbar button that shows and hides the tasks sidebar
/// (``ZenWindowSession/toggleTasksSidebar()``), with a badge of the task changes
/// the operator did not see yet (``ZenWindowSession/taskChangeCount``), hidden
/// at zero. Like the Artifacts button it reads its state in its own body, stays
/// enabled while a turn runs, and leaves the selected tab as it is.
struct ZenTasksToolbarButton: View {
    let session: ZenWindowSession

    var body: some View {
        let changeCount = session.taskChangeCount
        Button {
            session.toggleTasksSidebar()
        } label: {
            Label("Tasks", systemImage: "checklist")
                .zenToolbarUnreadBadge(changeCount)
        }
        .help(ZenTasksToolbarLogic.help(
            isPresented: session.isTasksSidebarPresented,
            unreadCount: changeCount
        ))
        .accessibilityValue(Text(ZenToolbarBadgeLogic.accessibilityValue(unreadCount: changeCount)))
    }
}
