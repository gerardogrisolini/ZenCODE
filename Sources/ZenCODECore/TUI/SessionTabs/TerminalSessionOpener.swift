//
//  TerminalSessionOpener.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  Opens another `zen` in a tab of this terminal and links to it.
//

import Foundation
import ToolCore
import ZenCODERuntime

struct TerminalSessionOpener: Sendable {
    private static let linkTimeout: Duration = .seconds(30)

    /// The environment of this `zen`, which tells the terminal.
    var environment = ProcessInfo.processInfo.environment
    /// The `zen` the tab runs: by default this one, as the system reports it.
    var executableURL = Bundle.main.executableURL

    /// Opens a tab with a new `zen` in `workingDirectory` and waits for it to
    /// connect. The user stays on their tab.
    ///
    /// Cancelling the task cancels the invitation; a tab already open stays.
    ///
    /// - Returns: The link to the new session, which closes when the peer is
    ///   released, and its tab.
    /// - Throws: ``TerminalTabError``, with
    ///   ``TerminalTabError/notLinked(tab:reason:)`` when the tab is open but
    ///   its `zen` did not connect, ``SessionLinkError`` when the invitation
    ///   cannot be created, and `CancellationError`.
    func open(
        workingDirectory: URL,
        agentName: String? = nil,
        modelID: String? = nil
    ) async throws -> (peer: SessionLinkPeer, tab: TerminalTab) {
        let host = try TerminalTabHost(environment: environment)
        guard let executable = executableURL?.standardizedFileURL.path,
              FileManager.default.isExecutableFile(atPath: executable) else {
            throw TerminalTabError.executableUnavailable
        }
        let directory = workingDirectory.standardizedFileURL.path
        let invitation = try await SessionLinkInvitation()
        // Once the peer is taken this leaves it connected.
        defer { invitation.cancel() }
        try Task.checkCancellation()
        let command = TerminalTabCommand.zen(
            executable: executable,
            workingDirectory: directory,
            sessionLinkPath: invitation.path,
            agentName: agentName,
            modelID: modelID,
            environment: environment
        )
        let tab = try await host.open(command, in: directory, environment: environment)
        do {
            return (try await invitation.accept(timeout: Self.linkTimeout), tab)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TerminalTabError.notLinked(tab: tab, reason: error.localizedDescription)
        }
    }
}
