//
//  ZenCODEApp.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The entry point of the ZenCODE app: the one window that hosts every
//  session, the Worktree window, and the menu bar commands. `--write-app-icon
//  PATH` writes the icon of the app bundle instead, for `zen --ui`, and exits.
//  Started from the link of a Live bridge, the executable is a feature of the
//  Core and no app.
//

import AppKit
import Foundation
import SwiftUI
import ZenAppSession

/// The entry point: `ZenCODE --write-app-icon PATH` writes the icon of the
/// `ZenCODE.app` bundle (``ZenAppIconExport``) and exits; any other command
/// line starts the app, whose output goes to its log when it runs from the
/// bundle (``ZenAppLog``). The process the Core starts for the tools of a Live
/// session (`ZenLiveFeatureProcess`) goes no further than the first line.
@main
enum ZenCODEMain {
    @MainActor
    static func main() {
        ZenLiveFeatureProcess.runIfStartedFromLink()
        if let status = ZenAppIconExport.run(arguments: CommandLine.arguments) {
            exit(status)
        }
        if ZenAppLaunchArguments.isApplicationBundle(Bundle.main.bundleURL) {
            ZenAppLog.redirectStandardOutput()
        }
        ZenCODEApp.main()
    }
}

/// The SwiftUI app. The application delegate owns the launcher of the
/// runtime, so the runtime outlives the window and shuts down when the app
/// quits.
///
/// The work is in one window, a `Window` scene, which hosts the sessions of
/// every project: no command, folder or worktree opens another one. Both
/// scenes match no external event: with a folder that macOS hands to the app,
/// SwiftUI would else close and open again the window, whose sessions would
/// close. ``ZenAppDelegate/application(_:open:)`` opens it instead.
struct ZenCODEApp: App {
    @NSApplicationDelegateAdaptor(ZenAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("ZenCODE", id: ZenWindowScene.id) {
            ZenWindowScene(launcher: appDelegate.launcher)
        }
        .defaultSize(width: 1100, height: 760)
        .windowResizability(.contentMinSize)
        // Also when macOS starts the app with a folder.
        .defaultLaunchBehavior(.presented)
        .handlesExternalEvents(matching: [])
        .commands {
            ZenMenuCommands(launcher: appDelegate.launcher)
        }
        // Asks how to close a worktree: the one of a `--worktree` launch
        // before the app quits, any other one when its last session closed,
        // also once the window above closed. It opens only when asked. The app
        // may quit while it is open, so it is never restored at the next
        // launch, and it adds no item to the Window menu.
        Window("Worktree", id: ZenWorktreeClosureWindow.id) {
            ZenWorktreeClosureWindow(launcher: appDelegate.launcher)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()
    }
}
