//
//  TerminalSessionTools+Opening.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  `sessions.open`: the project, agent, model, and prompt a call names, checked
//  before any tab opens, and the first prompt of the session.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension TerminalSessionTools {
    /// The folders a session can open in: the one of this session, then the
    /// known ones.
    func projects() async -> [URL] {
        let own = workingDirectory.standardizedFileURL
        return await [own] + KnownProjectFolders.read().filter { $0.standardizedFileURL.path != own.path }
    }

    func open(_ arguments: SessionToolArguments) async throws -> String {
        guard let chat else { throw CancellationError() }
        let projects = await projects()
        let project = try SessionToolTargets.project(named: arguments.requiredText("project"), among: projects)
        let prompt = try arguments.text("prompt").map(SessionToolPrompt.line(for:))
        let selection = try await SessionToolTargets.selection(
            agent: arguments.text("agent"),
            model: arguments.text("model"),
            in: chat.sessionHost.environment
        )
        let (peer, tab) = try await TerminalSessionOpener().open(
            workingDirectory: project,
            agentName: selection.agent?.id,
            modelID: selection.modelID
        )
        let session = add(peer: peer, tab: tab, project: project, among: projects)
        // Sent before the line of the session, which then counts it.
        var outcome: String?
        var failure: (any Error)?
        if let prompt {
            do {
                outcome = try await ask(.send, of: session, .object(["text": .string(prompt)]))
            } catch {
                failure = error
            }
        }
        let opened = "Opened \(await listLine(of: session))"
        if let failure {
            throw SessionToolError("\(opened) \(failure.localizedDescription)")
        }
        return [opened, outcome].compactMap(\.self).joined(separator: " ")
    }
}
