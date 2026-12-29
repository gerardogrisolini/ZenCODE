//
//  SessionToolTargets.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What a call of `sessions.open` names: the project, among those its host
//  knows, and the agent and model, among the configured ones.
//

import Foundation

/// The projects, agents, and models a `sessions.*` call can name.
public enum SessionToolTargets {
    // MARK: - Projects

    /// The name of `workspace`, with its path when another of `projects` has it
    /// too.
    public static func projectLabel(_ workspace: URL, among projects: [URL]) -> String {
        let name = workspace.lastPathComponent
        let namesakes = SessionToolNames.matches(name, in: projects) { [$0.lastPathComponent] }
        let quoted = SessionToolQuote.line(name, limit: 80)
        return namesakes.count > 1 ? "\(quoted) at \(path(of: workspace))" : quoted
    }

    private static func path(of workspace: URL) -> String {
        SessionToolQuote.line(PathPresentation.abbreviatedHome(workspace.standardizedFileURL.path), limit: 300)
    }

    /// The project of `projects` that `name` names: by its name, or by its path
    /// as the list writes it. No other folder can be named.
    public static func project(named name: String, among projects: [URL]) throws -> URL {
        let path = SessionToolQuote.line(name, limit: 300)
        if let project = projects.first(where: { $0.standardizedFileURL.path == name || Self.path(of: $0) == path }) {
            return project
        }
        let named = SessionToolNames.matches(name, in: projects) { [$0.lastPathComponent] }
        guard named.count == 1, let project = named.first else {
            let labels = (named.isEmpty ? projects : named)
                .map { projectLabel($0, among: projects) }
                .joined(separator: ", ")
            throw SessionToolError(
                named.isEmpty
                    ? "\(SessionToolQuote.line(name)) is not a known project. The known ones are: \(labels)."
                    : "\(SessionToolQuote.line(name)) names more than one project: give the path. They are: \(labels)."
            )
        }
        return project
    }

    // MARK: - Agents and models

    /// The configured agent and model that `agent` and `model` name; reads the
    /// settings, off the caller's actor.
    @concurrent
    public static func selection(
        agent agentName: String?,
        model modelName: String?,
        in environment: ChatSessionEnvironment
    ) async throws -> (agent: AgentProfile?, modelID: String?) {
        let agent = try agentName.map { name in
            let agents = try environment.hostedAgentProfiles ?? AgentProfileStore.loadRequired()
            // By name or id only: a number is no position in the list.
            return try only(name, "agent", in: agents, names: { [$0.id, $0.name] }) {
                "\(SessionToolQuote.line($0.displayName, limit: 60)) (id \(SessionToolQuote.line($0.id)))"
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
                "\(SessionToolQuote.line(model.displayTitle, limit: 60)) (id \(SessionToolQuote.line(model.id, limit: 120)))"
            }
        }
        return (agent, model?.id)
    }

    /// The only candidate that `name` names; the error lists the others.
    private static func only<Candidate>(
        _ name: String,
        _ kind: String,
        in candidates: [Candidate],
        names: (Candidate) -> [String],
        label: (Candidate) -> String
    ) throws -> Candidate {
        let named = SessionToolNames.matches(name, in: candidates, names: names)
        guard named.count == 1, let candidate = named.first else {
            let labels = (named.isEmpty ? candidates : named).map(label).joined(separator: ", ")
            throw SessionToolError(
                named.isEmpty
                    ? "\(SessionToolQuote.line(name)) is not a configured \(kind). The configured ones are: \(labels)."
                    : "\(SessionToolQuote.line(name)) names more than one \(kind): give the id. They are: \(labels)."
            )
        }
        return candidate
    }
}
