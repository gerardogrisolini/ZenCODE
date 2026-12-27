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
import ToolCore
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
        let name = workspace.lastPathComponent
        let namesakes = ZenLiveNames.matches(name, in: projects) { [$0.lastPathComponent] }
        let quoted = ZenLiveQuote.line(name, limit: 80)
        return namesakes.count > 1 ? "\(quoted) at \(Self.path(of: workspace))" : quoted
    }

    private static func path(of workspace: URL) -> String {
        ZenLiveQuote.line(PathPresentation.abbreviatedHome(workspace.standardizedFileURL.path), limit: 300)
    }

    /// The project `name` names: a known one, by its name or by its path as
    /// the list writes it. No other folder can be named.
    private func project(named name: String) throws -> URL {
        let projects = projects
        let path = ZenLiveQuote.line(name, limit: 300)
        if let project = projects.first(where: { $0.standardizedFileURL.path == name || Self.path(of: $0) == path }) {
            return project
        }
        let named = ZenLiveNames.matches(name, in: projects) { [$0.lastPathComponent] }
        guard named.count == 1, let project = named.first else {
            let labels = (named.isEmpty ? projects : named).map(projectLabel).joined(separator: ", ")
            throw ZenLiveToolError(
                named.isEmpty
                    ? "\(ZenLiveQuote.line(name)) is not a known project. The known ones are: \(labels)."
                    : "\(ZenLiveQuote.line(name)) names more than one project: give the path. They are: \(labels)."
            )
        }
        return project
    }

    // MARK: - Agents and models

    /// The configured agent and model that `agent` and `model` name; reads the
    /// settings, off the main actor.
    @concurrent
    private nonisolated static func selection(
        agent agentName: String?,
        model modelName: String?,
        in environment: ChatSessionEnvironment
    ) async throws -> (agent: AgentProfile?, modelID: String?) {
        let agent = try agentName.map { name in
            let agents = try environment.hostedAgentProfiles ?? AgentProfileStore.loadRequired()
            // By name or id only: a number is no position in the list.
            return try only(name, "agent", in: agents, names: { [$0.id, $0.name] }) {
                "\(ZenLiveQuote.line($0.displayName, limit: 60)) (id \(ZenLiveQuote.line($0.id)))"
            }
        }
        let model = try modelName.map { name in
            let models = ChatModelCatalog(environment: environment).sortedModels()
            if let model = models.first(where: { $0.id == name }) {
                return model
            }
            return try only(name, "model", in: models, names: { model in
                [model.id, model.modelID, model.displayTitle] + [model.llmID].compactMap(\.self)
            }) { model in
                "\(ZenLiveQuote.line(model.displayTitle, limit: 60)) (id \(ZenLiveQuote.line(model.id, limit: 120)))"
            }
        }
        return (agent, model?.id)
    }

    /// The only candidate that `name` names; the error lists the others.
    private nonisolated static func only<Candidate>(
        _ name: String,
        _ kind: String,
        in candidates: [Candidate],
        names: (Candidate) -> [String],
        label: (Candidate) -> String
    ) throws -> Candidate {
        let named = ZenLiveNames.matches(name, in: candidates, names: names)
        guard named.count == 1, let candidate = named.first else {
            let labels = (named.isEmpty ? candidates : named).map(label).joined(separator: ", ")
            throw ZenLiveToolError(
                named.isEmpty
                    ? "\(ZenLiveQuote.line(name)) is not a configured \(kind). The configured ones are: \(labels)."
                    : "\(ZenLiveQuote.line(name)) names more than one \(kind): give the id. They are: \(labels)."
            )
        }
        return candidate
    }

    // MARK: - Opening

    private static let windowClosed = ZenLiveToolError(
        "The window of the app is closed, so no session can open until the user opens it."
    )

    func open(_ arguments: ZenLiveToolArguments) async throws -> String {
        guard let runtime, window != nil else { throw Self.windowClosed }
        let liveSessionID = runtime.live.session?.id
        let workspace = try project(named: arguments.requiredText("project"))
        let line = try arguments.text("prompt").map(Self.line(for:))
        let selection = try await Self.selection(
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
                let reason = ZenLiveQuote.line(ZenWorkspaceWindow.describe(error), limit: 300)
                opening.result = .failure(ZenLiveToolError(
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
            throw ZenLiveToolError("\(opened) \(error.localizedDescription)")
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
