//
//  ZenSessionGuide+Opening.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 30/12/26.
//
//  `sessions.open`: the project, agent, and model a call names, checked
//  before anything opens, and an opening that may outlast its call.
//

import Foundation
import ZenCODECore

extension ZenSessionGuide {
    /// A session that this one opens.
    final class Opening {
        /// The folder it opens in.
        let workspace: URL
        /// Its ``projectLabel(_:)``.
        let project: String
        /// `nil` while it opens.
        var result: Result<String, any Error>?
        /// Its call was answered while it was opening.
        var outlastsCall = false
        /// The user chose to close the sessions opened by this one: it closes
        /// as soon as it opens.
        var isUnwanted = false

        /// Why it failed; `nil` when it did not.
        var failure: String? {
            if case let .failure(error) = result { error.localizedDescription } else { nil }
        }

        init(workspace: URL, project: String) {
            self.workspace = workspace
            self.project = project
        }
    }

    /// How long a call waits for the session it opens.
    private static let openingWait: Duration = .seconds(3)

    // MARK: - Projects

    /// The folders a session can open in.
    var projects: [URL] {
        window?.projectWorkspaces ?? []
    }

    /// The name of `workspace`, with its path when another project has it too.
    func projectLabel(_ workspace: URL) -> String {
        SessionToolTargets.projectLabel(workspace, among: projects)
    }

    // MARK: - Opening

    private static let windowClosed = SessionToolError(
        "The window of the app is closing, so no session can open."
    )

    func open(_ arguments: SessionToolArguments) async throws -> String {
        guard let runtime, window != nil else { throw Self.windowClosed }
        let workspace = try SessionToolTargets.project(named: arguments.requiredText("project"), among: projects)
        let line = try arguments.text("prompt").map(SessionToolPrompt.line(for:))
        let selection = try await SessionToolTargets.selection(
            agent: arguments.text("agent"),
            model: arguments.text("model"),
            in: runtime.sessionHost.environment
        )
        guard let window else { throw Self.windowClosed }
        // From here on it counts as guiding: no other session can guide it.
        try requireOwnLead()
        let opening = Opening(workspace: workspace, project: projectLabel(workspace))
        openings.append(opening)
        let (ended, end) = AsyncStream<Never>.makeStream()
        // On its own: neither the end of the call nor its cancellation stops it.
        Task {
            do {
                let session = try await window.openSession(
                    in: workspace,
                    agent: selection.agent,
                    modelID: selection.modelID,
                    isUnwanted: { opening.isUnwanted }
                )
                opening.result = Result { try didOpen(session, line: line) }
            } catch {
                let reason = SessionToolQuote.line(ZenWorkspaceWindow.describe(error), limit: 300)
                opening.result = .failure(SessionToolError(
                    "The session in \(opening.project) did not open. \(reason)"
                ))
            }
            end.finish()
            if opening.outlastsCall {
                didEnd(opening)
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

    /// Guides the session that opened and sends it the first prompt; `nil` when
    /// the window closed meanwhile, or the session was not wanted any more. The
    /// session stays as it is once this one closed or lost the tools.
    private func didOpen(_ session: ZenWindowSession?, line: String?) throws -> String {
        guard let session else { throw Self.windowClosed }
        guard let own = self.session, !own.isClosed else { throw Self.closed }
        guard own.hasSessionTools else { throw Self.toolsOff }
        try requireGuidable(session)
        guide(session, isNew: true)
        // Submitted before the headline, which then says what it does.
        let prompt = Result { try line.map { try submit($0, to: session) } }
        let opened = "Opened \(headline(of: session))"
        do {
            return [opened, try prompt.get()].compactMap(\.self).joined(separator: " ")
        } catch {
            throw SessionToolError("\(opened) \(error.localizedDescription)")
        }
    }

    /// `opening` ended after its call was answered: a failure shows, and is told
    /// by a notice, unless `sessions.list` tells it first. One that was not
    /// wanted any more says nothing: this session is leaving.
    private func didEnd(_ opening: Opening) {
        guard !opening.isUnwanted, let failure = opening.failure,
              let session, !session.isClosed, session.hasSessionTools else {
            openings.removeAll { $0 === opening }
            return
        }
        session.appendLocalNow(.local(text: failure, isFailure: true))
        startTurn()
    }

    /// What `sessions.list` says of the openings: those that go on and, once,
    /// those that failed after their call.
    func takeOpeningNews() -> [String] {
        pendingOpenings.map { "Still opening: a session in \($0.project)." }
            + takeFailedOpenings().compactMap(\.failure)
    }

    /// The openings that failed after their call and that nothing told yet:
    /// whoever takes them tells them.
    func takeFailedOpenings() -> [Opening] {
        let failed = openings.filter { $0.outlastsCall && $0.failure != nil }
        openings.removeAll { $0.outlastsCall && $0.failure != nil }
        return failed
    }
}
