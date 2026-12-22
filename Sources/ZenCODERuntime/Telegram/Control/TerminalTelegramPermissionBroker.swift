//
//  TerminalTelegramPermissionBroker.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 11/06/26.
//

import Foundation
import ToolCore

enum TerminalTelegramPermissionDecision: Sendable, Equatable {
    case allowOnce
    case allowAlways
    case deny
}

enum TerminalTelegramPermissionMessageResult: Sendable, Equatable {
    case notHandled
    case handled(reply: String?)
}

/// Outcome of a remote authorization request.
///
/// The handler contract is a `Bool`, but the terminal needs the reason behind a
/// refusal to tell the local operator whether the remote user declined, never
/// answered, or never received the request at all.
enum TerminalTelegramPermissionOutcome: Sendable, Equatable {
    /// The tool is not gated, or a previous decision already covers it.
    case notRequired
    case allowedOnce
    case allowedAlways
    case denied
    case timedOut
    /// The request could not be delivered to Telegram, so nobody could answer it.
    case undeliverable
    case cancelled
}

private enum TerminalTelegramPermissionResolution: Sendable, Equatable {
    case decision(TerminalTelegramPermissionDecision)
    case timedOut
    case undeliverable
    case cancelled
}

/// The permission requests of one channel, asked in the chat one at a time: a
/// reply decides the request the chat shows, so it names none.
actor TerminalTelegramPermissionBroker {
    static let defaultTimeoutNanoseconds: UInt64 = 600_000_000_000

    private struct PendingRequest {
        let id: UUID
        let request: AgentToolAuthorizationRequest
        let sendMessage: @Sendable (String) async -> Bool
        let continuation: CheckedContinuation<TerminalTelegramPermissionResolution, Never>
        /// Runs from the moment the request is asked.
        var timeoutTask: Task<Void, Never>?
        /// `true` once the chat received the request: a reply sent before,
        /// such as a second tap on the previous one, never decides it.
        var isShown = false
    }

    /// The requests waiting for a decision on each route, in arrival order:
    /// the first one is asked in the chat, the others wait for their turn.
    private var pendingRequestsByLease: [TerminalTelegramRouteLease: [PendingRequest]] = [:]
    /// Session-scoped "always" decisions, keyed exactly like the terminal
    /// authorizer's cache so the same command approved remotely is not asked
    /// again through a different surface.
    private var alwaysAllowedKeysByLease: [TerminalTelegramRouteLease: Set<String>] = [:]

    /// Returns `true` when this request needs no remote dialogue: either the
    /// tool is not gated, or a previous decision already covers it.
    func isAlreadyAuthorized(
        _ request: AgentToolAuthorizationRequest,
        lease: TerminalTelegramRouteLease
    ) -> Bool {
        guard LocalExecPermissionPolicy.gatedToolNames.contains(request.toolName) else {
            return true
        }
        let cacheKeys = Self.permissionCacheKeys(for: request)
        let allowed = alwaysAllowedKeysByLease[lease] ?? []
        if cacheKeys.allSatisfy(allowed.contains) {
            return true
        }
        guard request.toolName == "local.exec",
              LocalExecPermissionPolicy.isCommandPersistentlyAllowed(request.command) else {
            return false
        }
        // Kept for the lease, so permissions.json is not read again.
        alwaysAllowedKeysByLease[lease, default: []].formUnion(cacheKeys)
        return true
    }

    /// Requests remote authorization for a gated tool call.
    ///
    /// The gated set is the terminal authorizer's set — shell commands plus the
    /// destructive direct tools — so a remote turn cannot silently perform an
    /// operation that a local turn would have to confirm.
    func authorize(
        _ request: AgentToolAuthorizationRequest,
        lease: TerminalTelegramRouteLease,
        sendMessage: @escaping @Sendable (String) async -> Bool
    ) async -> TerminalTelegramPermissionOutcome {
        guard !isAlreadyAuthorized(request, lease: lease) else {
            return .notRequired
        }
        let cacheKeys = Self.permissionCacheKeys(for: request)

        let requestID = UUID()
        let resolution = await withTaskCancellationHandler(
            operation: {
                await withCheckedContinuation { continuation in
                    pendingRequestsByLease[lease, default: []].append(PendingRequest(
                        id: requestID,
                        request: request,
                        sendMessage: sendMessage,
                        continuation: continuation
                    ))
                    if pendingRequestsByLease[lease]?.count == 1 {
                        askFirstRequest(on: lease)
                    }
                }
            },
            onCancel: {
                Task(name: "ZenCODE.Telegram.permission-cancellation") {
                    await self.resolveRequest(id: requestID, lease: lease, resolution: .cancelled)
                }
            }
        )

        switch resolution {
        case .decision(.allowOnce):
            return .allowedOnce
        case .decision(.allowAlways):
            alwaysAllowedKeysByLease[lease, default: []].formUnion(cacheKeys)
            return .allowedAlways
        case .decision(.deny):
            return .denied
        case .cancelled:
            return .cancelled
        case .undeliverable:
            return .undeliverable
        case .timedOut:
            _ = await sendMessage(Self.permissionTimedOutMessage)
            return .timedOut
        }
    }

    /// Mirrors ``LocalExecPermissionPolicy``'s cache identity so both
    /// surfaces agree on what a previous "always" decision already covers.
    private static func permissionCacheKeys(
        for request: AgentToolAuthorizationRequest
    ) -> [String] {
        let identities: [String]
        if request.toolName == "local.exec" {
            let parsedIdentities = LocalExecPermissionPolicy
                .localExecPermissionCacheIdentities(for: request.command)
            identities = parsedIdentities.isEmpty ? [request.command] : parsedIdentities
        } else {
            identities = [request.command]
        }
        return identities.map {
            LocalExecPermissionPolicy.permissionCacheKey(
                toolName: request.toolName,
                identity: $0
            )
        }
    }

    /// Whether the chat shows a request on `lease` that waits for a decision.
    func isShowingRequest(on lease: TerminalTelegramRouteLease) -> Bool {
        shownRequest(on: lease) != nil
    }

    private func shownRequest(on lease: TerminalTelegramRouteLease) -> PendingRequest? {
        pendingRequestsByLease[lease]?.first.flatMap { $0.isShown ? $0 : nil }
    }

    func handleMessage(
        _ text: String,
        lease: TerminalTelegramRouteLease
    ) -> TerminalTelegramPermissionMessageResult {
        let decision = Self.permissionDecision(from: text)
        guard let shown = shownRequest(on: lease) else {
            return decision == nil ? .notHandled : .handled(reply: "No permission request is pending.")
        }
        guard let decision else {
            return .handled(reply: Self.pendingPermissionReminder)
        }
        resolveRequest(id: shown.id, lease: lease, resolution: .decision(decision))
        return .handled(reply: Self.permissionResolvedMessage(decision: decision))
    }

    /// The commands a permission request suggests, each with what it does.
    private static let suggestedReplies: [(command: String, effect: String)] = [
        ("/allow", "allow once"),
        ("/always", "allow always"),
        ("/deny", "reject")
    ]

    /// The lines that suggest ``suggestedReplies``, one per command.
    private static let suggestedReplyLines = suggestedReplies.map { "\($0.command) — \($0.effect)" }

    /// Where `text` contains the commands ZenCODE suggests, in order: the ones
    /// opening a line of ``suggestedReplyLines``. The same words anywhere
    /// else, in the command to authorize or in a response, are ordinary text.
    static func suggestedReplyRanges(in text: String) -> [Range<String.Index>] {
        zip(suggestedReplies, suggestedReplyLines).flatMap { reply, line in
            text.ranges(of: line)
                .filter { $0.lowerBound == text.startIndex || text[text.index(before: $0.lowerBound)].isNewline }
                .map { $0.lowerBound ..< text.index($0.lowerBound, offsetBy: reply.command.count) }
        }
        .sorted { $0.lowerBound < $1.lowerBound }
    }

    /// The decision of a permission reply (`/allow`, `/always`, `/deny`), or
    /// `nil` for any other text. What follows the command is ignored.
    static func permissionDecision(from text: String) -> TerminalTelegramPermissionDecision? {
        guard let command = text.split(whereSeparator: \.isWhitespace).first,
              command.hasPrefix("/") else {
            return nil
        }
        switch normalizedCommand(String(command)) {
        case "allow":
            return .allowOnce
        case "always":
            return .allowAlways
        case "deny":
            return .deny
        default:
            return nil
        }
    }

    static func permissionRequestMessage(request: AgentToolAuthorizationRequest) -> String {
        var lines = [
            "🔐 Permission required",
            "",
            request.title.nilIfBlank ?? "ZenCODE wants to run a gated operation.",
            "",
            "Tool:",
            request.toolName,
            "",
            "Directory:",
            request.workingDirectory,
            "",
            "Command:",
            request.command,
            ""
        ]
        if let deadline = Self.timeoutDescription(TerminalTelegramPermissionBroker.defaultTimeoutNanoseconds) {
            lines.append("Reply within \(deadline):")
        } else {
            lines.append("Reply with:")
        }
        lines.append(contentsOf: suggestedReplyLines)
        return lines.joined(separator: "\n")
    }

    private static func timeoutDescription(_ timeoutNanoseconds: UInt64) -> String? {
        guard timeoutNanoseconds > 0 else {
            return nil
        }
        let seconds = Int(timeoutNanoseconds / 1_000_000_000)
        guard seconds >= 60 else {
            return seconds <= 0 ? nil : "\(seconds)s"
        }
        let minutes = seconds / 60
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    /// Asks the first request waiting on `lease` in the chat and starts its
    /// timeout.
    private func askFirstRequest(on lease: TerminalTelegramRouteLease) {
        guard let asked = pendingRequestsByLease[lease]?.first else { return }
        pendingRequestsByLease[lease]?[0].timeoutTask = makeTimeoutTask(requestID: asked.id, lease: lease)
        Task(name: "ZenCODE.Telegram.permission-request") {
            // A request nobody received must fail closed at once instead of
            // holding the turn until the timeout.
            if await asked.sendMessage(Self.permissionRequestMessage(request: asked.request)) {
                self.markShown(asked.id, lease: lease)
            } else {
                self.resolveRequest(id: asked.id, lease: lease, resolution: .undeliverable)
            }
        }
    }

    private func markShown(_ requestID: UUID, lease: TerminalTelegramRouteLease) {
        guard pendingRequestsByLease[lease]?.first?.id == requestID else { return }
        pendingRequestsByLease[lease]?[0].isShown = true
    }

    private func makeTimeoutTask(
        requestID: UUID,
        lease: TerminalTelegramRouteLease
    ) -> Task<Void, Never> {
        Task(name: "ZenCODE.Telegram.permission-timeout") { [weak self] in
            do {
                try await Task.sleep(nanoseconds: TerminalTelegramPermissionBroker.defaultTimeoutNanoseconds)
            } catch {
                return
            }
            await self?.resolveRequest(id: requestID, lease: lease, resolution: .timedOut)
        }
    }

    /// Ends the request `requestID` with `resolution` and, when it was the one
    /// the chat showed, asks the next one. A request already ended changes
    /// nothing.
    private func resolveRequest(
        id requestID: UUID,
        lease: TerminalTelegramRouteLease,
        resolution: TerminalTelegramPermissionResolution
    ) {
        guard let index = pendingRequestsByLease[lease]?.firstIndex(where: { $0.id == requestID }),
              let resolved = pendingRequestsByLease[lease]?.remove(at: index) else {
            return
        }
        resolved.timeoutTask?.cancel()
        resolved.continuation.resume(returning: resolution)
        if pendingRequestsByLease[lease]?.isEmpty == true {
            pendingRequestsByLease.removeValue(forKey: lease)
        } else if index == 0 {
            askFirstRequest(on: lease)
        }
    }

    private static func normalizedCommand(_ rawCommand: String) -> String {
        var command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if command.hasPrefix("/") {
            command.removeFirst()
        }
        if let botNameStart = command.firstIndex(of: "@") {
            command = String(command[..<botNameStart])
        }
        return command
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    private static func permissionResolvedMessage(
        decision: TerminalTelegramPermissionDecision
    ) -> String {
        switch decision {
        case .allowOnce:
            return "✅ Permission allowed once. Continuing."
        case .allowAlways:
            return "✅ Permission allowed always. Continuing."
        case .deny:
            return "⛔ Permission denied. The operation will not run."
        }
    }

    private static let permissionTimedOutMessage =
        "⌛ Permission request timed out. The operation will not run."

    private static let pendingPermissionReminder =
        "🔐 Permission request pending. Reply with:\n" + suggestedReplyLines.joined(separator: "\n")
}
