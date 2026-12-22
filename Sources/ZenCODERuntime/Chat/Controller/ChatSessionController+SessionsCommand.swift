//
//  ChatSessionController+SessionsCommand.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension ChatSessionController {
    // MARK: - /sessions

    /// What `/sessions` does with `rawArguments`: a keyword (`delete`, `new`,
    /// `save`, `compact`, `memory`, `restore [entry-id]`) in any case, nothing
    /// for the list, otherwise a name to save the session as (`context`
    /// included: it is not a keyword). `/sessions memory` runs the same step as
    /// `/memory context`; it is an alias for the operators who already type it,
    /// and no help line or completion offers it.
    nonisolated static func savedSessionCommandAction(
        rawArguments: String
    ) -> ChatSavedSessionCommandAction {
        let trimmedArguments = rawArguments.trimmingCharacters(in: .whitespacesAndNewlines)
        // Split into subcommand + remainder for keyword-based actions.
        let firstSpace = trimmedArguments.firstIndex(of: " ")
        let subcommand: String
        let remainder: String
        if let firstSpace {
            subcommand = String(trimmedArguments[..<firstSpace]).lowercased()
            remainder = String(trimmedArguments[trimmedArguments.index(after: firstSpace)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            subcommand = trimmedArguments.lowercased()
            remainder = ""
        }

        switch subcommand {
        case "":
            return .list
        case "delete":
            return .delete
        case "new":
            return .newSession
        case "save":
            return .saveActive
        case "compact":
            return .compact
        case "memory":
            return .memory
        case "restore":
            return .restore(entryID: remainder)
        default:
            return .saveNamed(trimmedArguments)
        }
    }

    /// `/sessions` and its actions. The arguments follow `/sessions`, so the
    /// `/session` alias always lists the saved sessions, as it always did.
    func runSessionsCommand(line: String) async -> ChatCommandOutcome {
        let rawArguments = ChatCommandRegistry.arguments(from: line, commandPrefix: "/sessions")
        switch Self.savedSessionCommandAction(rawArguments: rawArguments) {
        case .list:
            return await savedSessionListCommand()
        case .delete:
            return await savedSessionDeleteCommand()
        case .newSession:
            return await newSessionCommand()
        case .saveActive:
            return await saveActiveSessionCommand()
        case .compact:
            return await compactSessionCommand()
        case .memory:
            return await sessionMemoryCommand()
        case let .restore(entryID):
            return await restoreCheckpointCommand(entrySpecifier: entryID)
        case let .saveNamed(name):
            return await saveSessionCommand(named: name)
        }
    }

    /// `/sessions`: picks a saved session and loads it
    /// (``chooseSavedSession()``).
    func savedSessionListCommand() async -> ChatCommandOutcome {
        do {
            return ChatCommandOutcome(notices: try await chooseSavedSession().notices)
        } catch {
            return Self.failedCommand(error)
        }
    }

    /// Loads the saved session `name` a channel picked from a saved-session
    /// menu it presents itself (``savedSessions()``), as a confirmed
    /// `/sessions` menu loads it (``loadSavedSession(_:checkpointEntryID:)``).
    /// A name of no saved session of the project is
    /// ``ChatSessionNotice/savedSessionNotFound(name:)``.
    public func loadSavedSessionSelection(named name: String) async -> ChatCommandOutcome {
        do {
            guard let session = try savedSessions().first(where: { $0.name == name }) else {
                return ChatCommandOutcome(notices: [.savedSessionNotFound(name: name)])
            }
            return ChatCommandOutcome(notices: try await loadSavedSession(session).notices)
        } catch {
            return Self.failedCommand(error)
        }
    }

    /// `/sessions delete` (``chooseSavedSessionsToDelete()``).
    func savedSessionDeleteCommand() async -> ChatCommandOutcome {
        do {
            return ChatCommandOutcome(notices: try await chooseSavedSessionsToDelete().notices)
        } catch {
            return Self.failedCommand(error)
        }
    }

    /// `/sessions new`: resets the runtime conversation and starts a fresh,
    /// unsaved session (``startNewSession(newSessionID:)``) with the ID the
    /// slot mints (``mintNewSessionID()``), between the channel's steps
    /// around a new session (``ChatIncarnationChange/newSessionWillStart``
    /// and ``ChatIncarnationChange/newSessionDidStart``).
    func newSessionCommand() async -> ChatCommandOutcome {
        do {
            await channelHooks?.incarnationDidChange(reason: .newSessionWillStart)
            let outcome = try await startNewSession(newSessionID: mintNewSessionID())
            await channelHooks?.incarnationDidChange(reason: .newSessionDidStart)
            return ChatCommandOutcome(notices: outcome.notices)
        } catch {
            return Self.failedCommand(error)
        }
    }

    /// The ID of the session `/sessions new` starts: in a host's slot, the
    /// slot's prefix and a new UUID (``ChatSlotDescriptor/sessionIDPrefix``);
    /// otherwise ``mintedSessionID()``.
    func mintNewSessionID() -> String {
        if let binding = hostBinding, let host = binding.host,
           let sessionID = host.mintSessionID(in: binding.slotID) {
            return sessionID
        }
        return Self.mintedSessionID()
    }

    /// The ID of a new session outside a host's slot.
    nonisolated static func mintedSessionID() -> String {
        mintedSessionID(prefix: ChatSlotDescriptor.defaultSessionIDPrefix)
    }

    /// `prefix`, a dash, and a new lowercased UUID: the format of every
    /// session ID the controller and the host mint.
    package nonisolated static func mintedSessionID(prefix: String) -> String {
        "\(prefix)-\(UUID().uuidString.lowercased())"
    }

    /// `/sessions save` (``saveActiveSession(contextWindow:)``), with the
    /// context window the channel shows.
    func saveActiveSessionCommand() async -> ChatCommandOutcome {
        let contextWindow = await channelHooks?.commandContextWindow() ?? nil
        return ChatCommandOutcome(
            notices: await saveActiveSession(contextWindow: contextWindow).notices
        )
    }

    /// `/sessions <name>` (``saveSession(named:contextWindow:)``), with the
    /// context window the channel shows.
    func saveSessionCommand(named rawName: String) async -> ChatCommandOutcome {
        let contextWindow = await channelHooks?.commandContextWindow() ?? nil
        return ChatCommandOutcome(
            notices: await saveSession(named: rawName, contextWindow: contextWindow).notices
        )
    }

    /// `/sessions compact` (``compactSession(maxTokensOverride:)``), bounded
    /// by the maximum of the context window the channel shows when it is
    /// positive; the channel shows the compacted window.
    func compactSessionCommand() async -> ChatCommandOutcome {
        do {
            let contextWindow = await channelHooks?.commandContextWindow() ?? nil
            let runtimeMaxTokens = contextWindow?.maxTokens
                .flatMap { $0 > 0 ? $0 : nil }
            let outcome = try await compactSession(maxTokensOverride: runtimeMaxTokens)
            if let compactedWindow = outcome.contextWindow {
                await channelHooks?.incarnationDidChange(
                    reason: .sessionDidCompact(contextWindow: compactedWindow)
                )
            }
            return ChatCommandOutcome(notices: [outcome.notice])
        } catch {
            return Self.failedCommand(error)
        }
    }

    /// `/sessions restore [entry-id]`: restores the active session in place
    /// from a checkpoint entry; without one the host picks it
    /// (``chooseCheckpointEntry()``, ``restoreFromCheckpoint(entryID:)``).
    func restoreCheckpointCommand(entrySpecifier: String) async -> ChatCommandOutcome {
        do {
            let outcome: ChatSessionOperationOutcome
            if entrySpecifier.isEmpty {
                outcome = try await chooseCheckpointEntry()
            } else {
                outcome = try await restoreFromCheckpoint(entryID: entrySpecifier)
            }
            return ChatCommandOutcome(notices: outcome.notices)
        } catch {
            return Self.failedCommand(error)
        }
    }
}
