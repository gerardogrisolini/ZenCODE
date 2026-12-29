//
//  ZenLiveSessionTools+Opening.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  `sessions.open`: the project, agent, and model a call names, checked
//  before anything opens, and an opening that may outlast its call.
//

import Foundation
import ZenCODECore

extension ZenLiveSessionTools {
    /// A session that Live opens.
    final class Opening {
        let project: String
        /// The Live session that asked for it.
        let liveSessionID: UUID?
        /// `nil` while it opens.
        var result: Result<String, any Error>?
        /// Its call was answered while it was opening.
        var outlastsCall = false

        /// Why it failed; `nil` when it did not.
        var failure: String? {
            if case let .failure(error) = result { error.localizedDescription } else { nil }
        }

        init(project: String, liveSessionID: UUID?) {
            self.project = project
            self.liveSessionID = liveSessionID
        }
    }

    /// How long a call waits for the session it opens.
    private static let openingWait: Duration = .seconds(3)

    // MARK: - Projects

    /// The folders a session can open in.
    var projects: [URL] {
        window?.projectWorkspaces ?? runtime?.projects.projects ?? []
    }

    /// The name of `workspace`, with its path when another project has it too.
    func projectLabel(_ workspace: URL) -> String {
        SessionToolTargets.projectLabel(workspace, among: projects)
    }

    // MARK: - Opening

    private static let windowClosed = SessionToolError(
        "The window of the app is closed, so no session can open until the user opens it."
    )

    func open(_ arguments: SessionToolArguments) async throws -> String {
        guard let runtime, window != nil else { throw Self.windowClosed }
        let liveSessionID = runtime.live.session?.id
        let workspace = try SessionToolTargets.project(named: arguments.requiredText("project"), among: projects)
        let line = try arguments.text("prompt").map(SessionToolPrompt.line(for:))
        let selection = try await SessionToolTargets.selection(
            agent: arguments.text("agent"),
            model: arguments.text("model"),
            in: runtime.sessionHost.environment
        )
        guard runtime.live.session?.id == liveSessionID else { throw Self.notRunning }
        guard let window else { throw Self.windowClosed }

        let opening = Opening(project: projectLabel(workspace), liveSessionID: liveSessionID)
        openings.append(opening)
        let (ended, end) = AsyncStream<Never>.makeStream()
        // On its own: neither the end of the call nor its cancellation stops it.
        Task {
            do {
                let session = try await window.openSession(
                    in: workspace,
                    agent: selection.agent,
                    modelID: selection.modelID
                )
                opening.result = Result { try didOpen(session, line: line, for: liveSessionID) }
            } catch {
                let reason = SessionToolQuote.line(ZenWorkspaceWindow.describe(error), limit: 300)
                opening.result = .failure(SessionToolError(
                    "The session in \(opening.project) did not open. \(reason)"
                ))
            }
            end.finish()
            if opening.outlastsCall {
                self.runtime?.live.notices.openingDidEnd(opening)
            }
        }
        let limit = Task {
            try? await Task.sleep(for: Self.openingWait)
            end.finish()
        }
        for await _ in ended {}
        limit.cancel()
        guard let result = opening.result else {
            opening.outlastsCall = true
            return "The session in \(opening.project) is still opening. It goes on by itself"
                + (line == nil ? "" : " and then gets the prompt")
                + ": do not open it again. It will be in sessions.list."
        }
        openings.removeAll { $0 === opening }
        return try result.get()
    }

    /// Sends the first prompt to the session that opened; `nil` when the window
    /// closed meanwhile. A session that opens once the Live session
    /// `liveSessionID` ended stays as it is.
    private func didOpen(_ session: ZenWindowSession?, line: String?, for liveSessionID: UUID?) throws -> String {
        guard let session else { throw Self.windowClosed }
        guard let live = runtime?.live, live.session?.id == liveSessionID else { throw Self.notRunning }
        live.guide(session)
        live.notices.sessionDidOpen(session)
        // Submitted before the headline, which then says what it does.
        let prompt = Result { try line.map { try submit($0, to: session) } }
        let opened = "Opened \(headline(of: session))"
        do {
            return [opened, try prompt.get()].compactMap(\.self).joined(separator: " ")
        } catch {
            throw SessionToolError("\(opened) \(error.localizedDescription)")
        }
    }

    /// What `sessions.list` says of the openings no call told the end of: those
    /// that still go on and, once, those that failed. A notice tells the failure
    /// too, unless the list does it first.
    func takeOpeningNews() -> [String] {
        openings.removeAll { $0.liveSessionID != runtime?.live.session?.id }
        let news = openings.compactMap { opening in
            switch opening.result {
            case nil: "Still opening: a session in \(opening.project)."
            case let .failure(error): error.localizedDescription
            case .success: nil
            }
        }
        openings.removeAll { $0.result != nil }
        return news
    }
}
