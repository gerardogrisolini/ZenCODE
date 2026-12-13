//
//  ZenCODEACPBridge+ClientSystemPrompt.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  The standard ACP `systemPrompt` of `session/new`, `session/load`, and
//  `session/resume`: the text a client appends to the instructions ZenCODE
//  composes for a session. It belongs to the live incarnation only: it is
//  never saved and never restored from a saved session, so the client sends
//  it again at every open.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// The answer to the restore of a live session whose appended system prompt
    /// changes while a prompt (or another reconfiguration) holds it.
    static let liveSessionClientSystemPromptBusyMessage =
        "Cannot change the system prompt of the session while a prompt is running."

    /// The text `params.systemPrompt` appends to the system prompt of the
    /// session, as ACP specifies it: `{ "mode": "append", "content": [{ "type":
    /// "text", "text": … }, …] }`. The texts of the blocks are joined with a
    /// blank line.
    ///
    /// - `nil`: the request has no `systemPrompt`, or it is `null`: the client
    ///   asks for nothing, and a session that is already live keeps its text.
    /// - A string (empty when every block is blank): the text to append. A
    ///   blank text appends nothing, but is still an answer: a restore of a live
    ///   session takes it as the removal of the text it holds.
    ///
    /// Any other shape (a `mode` other than `append`, `override` included, a
    /// `content` that is not an array or is empty, a block that is not a `text`
    /// block with a string `text`) is `ACPError.invalidParams` (`-32602`).
    /// Handlers read it before they create, register, or load anything.
    static func clientSystemPrompt(from params: [String: Any]) throws -> String? {
        guard let value = params["systemPrompt"], !(value is NSNull) else {
            return nil
        }
        guard let systemPrompt = value as? [String: Any],
              systemPrompt["mode"] as? String == "append",
              let content = systemPrompt["content"] as? [Any],
              !content.isEmpty else {
            throw invalidClientSystemPromptError
        }
        var texts: [String] = []
        for block in content {
            guard let block = block as? [String: Any],
                  block["type"] as? String == "text",
                  let text = block["text"] as? String else {
                throw invalidClientSystemPromptError
            }
            if text.nilIfBlank != nil {
                texts.append(text)
            }
        }
        return texts.joined(separator: "\n\n")
    }

    private static var invalidClientSystemPromptError: ACPError {
        ACPError.invalidParams(
            "systemPrompt must be an object with mode \"append\" and a non-empty content array of text blocks."
        )
    }

    /// The text a session keeps: the parsed one without the blank text.
    static func normalizedClientSystemPrompt(_ text: String?) -> String? {
        text?.nilIfBlank == nil ? nil : text
    }

    /// The prompt sections of a session: the ones ZenCODE composes for its
    /// working directory, tool grant, and agent
    /// (``resolvedPromptSections(providedSystemPrompt:cwd:allowedToolNames:selectedAgent:)``,
    /// whose public API is unchanged), with `clientSystemPrompt`, the text the
    /// client appended, after them and a blank line, and with the section that
    /// names `additionalDirectories`, the workspace roots the client added,
    /// after the dynamic context (see
    /// ``additionalDirectoriesSection(_:)``). Every composition of a live
    /// session goes through it, so no recomposition drops the text or the
    /// roots.
    func composedPromptSections(
        cwd: String,
        allowedToolNames: Set<String>?,
        selectedAgent: AgentProfile?,
        clientSystemPrompt: String?,
        additionalDirectories: [URL] = []
    ) -> SystemPromptSections {
        let sections = resolvedPromptSections(
            providedSystemPrompt: nil,
            cwd: cwd,
            allowedToolNames: allowedToolNames,
            selectedAgent: selectedAgent
        )
        let clientSystemPrompt = Self.normalizedClientSystemPrompt(clientSystemPrompt)
        guard clientSystemPrompt != nil || !additionalDirectories.isEmpty else {
            return sections
        }
        return SystemPromptSections(
            systemPrompt: clientSystemPrompt.map {
                Self.appending($0, to: sections.systemPrompt)
            } ?? sections.systemPrompt,
            dynamicContext: Self.appending(
                additionalDirectories: additionalDirectories,
                toDynamicContext: sections.dynamicContext
            )
        )
    }

    private static func appending(_ clientSystemPrompt: String, to systemPrompt: String) -> String {
        systemPrompt.nilIfBlank == nil
            ? clientSystemPrompt
            : systemPrompt + "\n\n" + clientSystemPrompt
    }

    /// `systemPrompt` as the saved session records it: without the text the
    /// client appended, which is never saved, so a saved session loads (in the
    /// terminal, by `/sessions`) as ZenCODE composes it. The system prompt of
    /// a session whose text is not its suffix is unchanged.
    static func persistedSystemPrompt(
        _ systemPrompt: String?,
        removing clientSystemPrompt: String?
    ) -> String? {
        guard let systemPrompt,
              let clientSystemPrompt = normalizedClientSystemPrompt(clientSystemPrompt) else {
            return systemPrompt
        }
        // The configuration trims the end of the prompt it holds.
        let appended = clientSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if systemPrompt == appended {
            return nil
        }
        let suffix = "\n\n" + appended
        guard systemPrompt.hasSuffix(suffix) else {
            return systemPrompt
        }
        return String(systemPrompt.dropLast(suffix.count))
    }

    /// Applies the system prompt that the restore of the live incarnation
    /// `epoch` of `sessionID` brings: `requested` is what
    /// ``clientSystemPrompt(from:)`` read, `nil` when the request has none and
    /// the session keeps its text. A text equal to the session's changes
    /// nothing and reserves nothing. Otherwise it replaces the incarnation's
    /// text as a reconfiguration, reserved in the host so that no prompt runs
    /// meanwhile (answered ``liveSessionClientSystemPromptBusyMessage`` while
    /// one does): the prompt sections are composed again with it, a new
    /// revision, and the runner's history, and the runner session is created
    /// again from the configuration, so the session keeps its history, epoch,
    /// controller, and title. A failed creation is logged only: the next turn
    /// creates it from the same configuration.
    ///
    /// A `session/close`, a replacement of the id, or a shutdown that lands
    /// meanwhile fences it with `lifecycleOperationFenceError()`.
    func reconcileLiveSessionClientSystemPrompt(
        _ requested: String?,
        sessionID: String,
        epoch: UInt64,
        operation: UInt64
    ) async throws {
        guard let requested,
              let session = liveSession(id: sessionID, epoch: epoch) else {
            return
        }
        let clientSystemPrompt = Self.normalizedClientSystemPrompt(requested)
        guard clientSystemPrompt != session.clientSystemPrompt else {
            return
        }
        let (reservation, _) = try await reserveReconfiguration(
            of: session,
            busyMessage: Self.liveSessionClientSystemPromptBusyMessage
        )
        do {
            try ensureLifecycleOperationLive(operation)
            // The history the runner holds now, the turns another channel of
            // the slot ran included: the reservation keeps every turn out.
            let snapshot = await sessionRunner.snapshotSession(id: sessionID)
            try ensureLifecycleOperationLive(operation)
            guard var current = liveSession(id: sessionID, epoch: epoch) else {
                throw lifecycleOperationFenceError()
            }
            current.clientSystemPrompt = clientSystemPrompt
            let configuration = reconfiguredLiveSessionConfiguration(
                of: current,
                allowedToolNames: current.configuration.allowedToolNames,
                history: snapshot?.history ?? current.configuration.history
            )
            // Written while the reservation keeps every prompt out: the next
            // one reads the new prompt.
            updateLiveSession(id: sessionID, epoch: epoch) { live in
                live = sessionState(
                    configuration: configuration,
                    selectedAgent: live.selectedAgent,
                    inheriting: live
                )
                live.clientSystemPrompt = clientSystemPrompt
            }
            // Only a runner that holds the session is told: an entry without
            // a runner session gets one from its first turn.
            if snapshot != nil {
                do {
                    try await sessionRunner.createSession(configuration: configuration)
                } catch {
                    ZenLogger.warning(
                        .viewModelRuntime,
                        "ACP session \(sessionID) keeps its system prompt for its next turn: \(error.localizedDescription)"
                    )
                }
                try await ensureLifecycleOperationLiveAfterSessionWrite(
                    operation,
                    sessionID: sessionID
                )
            }
            guard await host.releaseReconfiguration(reservation) else {
                throw lifecycleOperationFenceError()
            }
        } catch {
            await host.releaseReconfiguration(reservation)
            throw error
        }
    }
}
