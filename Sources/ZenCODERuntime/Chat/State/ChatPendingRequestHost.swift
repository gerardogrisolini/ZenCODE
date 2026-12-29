//
//  ChatPendingRequestHost.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/11/26.
//

import Foundation

/// An interaction host that publishes each request in the snapshot of a
/// ``ChatSessionStateReducer`` (``ChatSessionSnapshot/pendingRequests``) and
/// waits until the client answers it.
///
/// The client renders the pending requests from the snapshot and answers each
/// one with ``resolve(_:answer:)``; anyone holding the host can resolve a
/// request, whichever view presented it. A `nil` answer is a refusal, as for
/// every ``ChatInteractionHost``. Cancelling the task that waits on a request
/// refuses it too, and ``cancelPendingRequests()`` refuses every open one.
/// Each request resumes exactly once, then leaves the snapshot.
///
/// The controller asks for menus, text, and attachments only when the matching
/// capability is declared, so the client declares in `capabilities` what it
/// renders. Workspace access has no capability: the controller asks for it
/// whenever the selected tools need the folder, so the host publishes it only
/// when the client gates folder access (`gatesWorkspaceAccess`), and grants
/// it at once otherwise, like the protocol's default.
@ChatSessionActor
public final class ChatPendingRequestHost: ChatInteractionHost {
    public nonisolated let capabilities: ChatChannelCapabilities
    /// The reducer whose snapshot publishes the requests.
    public let reducer: ChatSessionStateReducer
    /// `true` when workspace access is published and waits for the client;
    /// `false` when it is granted without asking.
    public nonisolated let gatesWorkspaceAccess: Bool
    private let openExternalHandler: (@Sendable (ChatOpenTarget) async throws -> Void)?
    /// The channel's own host, asked every request too when the slot mirrors
    /// its requests (``ChatSlotDescriptor/mirrorsRequests``): the first of the
    /// two to answer, or to refuse, decides, and the other is cancelled and
    /// awaited before the call returns. Set right after `init`.
    var channelHost: (any ChatInteractionHost)?
    private var pending: [UUID: PendingRequest] = [:]

    private struct PendingRequest {
        let kind: ChatPendingRequest.Kind
        /// See ``userOnlyRequestIDs``.
        let isUserOnly: Bool
        let continuation: CheckedContinuation<ChatPendingRequest.Answer?, Never>
    }

    /// `openExternal` opens a file or URL for
    /// ``ChatInteractionHost/openExternal(_:)``; without it the host cannot
    /// open anything and throws, like the protocol's default.
    public nonisolated init(
        reducer: ChatSessionStateReducer,
        capabilities: ChatChannelCapabilities,
        gatesWorkspaceAccess: Bool = false,
        openExternal: (@Sendable (ChatOpenTarget) async throws -> Void)? = nil
    ) {
        self.reducer = reducer
        self.capabilities = capabilities
        self.gatesWorkspaceAccess = gatesWorkspaceAccess
        self.openExternalHandler = openExternal
    }

    // MARK: - Answers

    /// Answers the request `id` and resumes the call waiting on it. Returns
    /// `false`, changing nothing, when no such request is open or when
    /// `answer` does not answer its kind (see ``ChatPendingRequest/Answer``).
    @discardableResult
    public func resolve(_ id: UUID, answer: ChatPendingRequest.Answer?) -> Bool {
        guard let request = pending[id] else { return false }
        if let answer, !request.kind.accepts(answer) {
            return false
        }
        pending[id] = nil
        reducer.removePendingRequest(id: id)
        request.continuation.resume(returning: answer)
        return true
    }

    /// The open requests that no `sessions.*` call can answer: consents, folder
    /// access, attachments, and whatever a call may not answer for the user
    /// (``ChatRequestOrigin/allowsSessionTools``).
    package var userOnlyRequestIDs: Set<UUID> {
        Set(pending.filter(\.value.isUserOnly).keys)
    }

    /// ``resolve(_:answer:)`` for a `sessions.*` call: `false`, changing
    /// nothing, for one of ``userOnlyRequestIDs`` too.
    package func resolve(_ id: UUID, forSessionTool answer: ChatPendingRequest.Answer?) -> Bool {
        guard pending[id]?.isUserOnly == false else { return false }
        return resolve(id, answer: answer)
    }

    /// Refuses every open request, oldest first, for a client that goes away.
    public func cancelPendingRequests() {
        for request in reducer.snapshot.pendingRequests {
            resolve(request.id, answer: nil)
        }
        // The snapshot lists every open request of this host, as both change
        // together; this pass refuses one it would miss all the same.
        for id in Array(pending.keys) {
            resolve(id, answer: nil)
        }
    }

    // MARK: - ChatInteractionHost

    public func requestToolConsent(
        _ request: AgentToolAuthorizationRequest
    ) async -> ChatConsentDecision? {
        guard case let .consent(decision)? = await ask(.toolConsent(request), onChannel: {
            await $0.requestToolConsent(request).map { .consent($0) }
        }) else { return nil }
        return decision
    }

    public func chooseOne(
        title: String,
        items: [ChatChoiceItem],
        selectedID: String?
    ) async -> String? {
        guard case let .choice(id)? = await ask(
            .chooseOne(title: title, items: items, selectedID: selectedID),
            onChannel: {
                await $0.chooseOne(title: title, items: items, selectedID: selectedID).map { .choice($0) }
            }
        ) else { return nil }
        return id
    }

    public func chooseMany(
        title: String,
        items: [ChatChoiceItem],
        selectedIDs: Set<String>
    ) async -> Set<String>? {
        guard case let .choices(ids)? = await ask(
            .chooseMany(title: title, items: items, selectedIDs: selectedIDs),
            onChannel: {
                await $0.chooseMany(title: title, items: items, selectedIDs: selectedIDs).map { .choices($0) }
            }
        ) else { return nil }
        return ids
    }

    public func chooseManyWithFocus(
        title: String,
        items: [ChatChoiceItem],
        selectedIDs: Set<String>,
        focusedID: String?,
        toggleLabel: String,
        confirmLabel: String
    ) async -> ChatFocusedChoice? {
        guard case let .focusedChoice(choice)? = await ask(
            .chooseManyWithFocus(
                title: title,
                items: items,
                selectedIDs: selectedIDs,
                focusedID: focusedID,
                toggleLabel: toggleLabel,
                confirmLabel: confirmLabel
            ),
            onChannel: {
                await $0.chooseManyWithFocus(
                    title: title,
                    items: items,
                    selectedIDs: selectedIDs,
                    focusedID: focusedID,
                    toggleLabel: toggleLabel,
                    confirmLabel: confirmLabel
                ).map { .focusedChoice($0) }
            }
        ) else { return nil }
        return choice
    }

    public func readLine(prompt: String) async -> String? {
        guard case let .text(line)? = await ask(.readLine(prompt: prompt), onChannel: {
            await $0.readLine(prompt: prompt).map { .text($0) }
        }) else { return nil }
        return line
    }

    public func requestWorkspaceAccess(_ request: ChatWorkspaceAccessRequest) async -> Bool {
        guard gatesWorkspaceAccess else { return true }
        guard case let .workspaceAccess(granted)? = await ask(.workspaceAccess(request), onChannel: {
            .workspaceAccess(granted: await $0.requestWorkspaceAccess(request))
        }) else {
            return false
        }
        return granted
    }

    public func openExternal(_ target: ChatOpenTarget) async throws {
        guard let openExternalHandler else {
            throw ChatOpenExternalUnsupportedError()
        }
        try await openExternalHandler(target)
    }

    public func pickAttachment(startingAt directory: URL) async -> URL? {
        guard case let .attachment(url)? = await ask(.pickAttachment(startingAt: directory), onChannel: {
            await $0.pickAttachment(startingAt: directory).map { .attachment($0) }
        }) else {
            return nil
        }
        return url
    }

    /// An empty selection counts as a cancellation, so it answers `nil`.
    public func pickAttachments(startingAt directory: URL) async -> [URL]? {
        guard case let .attachments(urls)? = await ask(.pickAttachments(startingAt: directory), onChannel: {
            await $0.pickAttachments(startingAt: directory).map { .attachments($0) }
        }), !urls.isEmpty else {
            return nil
        }
        return urls
    }

    // MARK: - Waiting

    /// Publishes a request of `kind` and waits for its answer: `nil` when the
    /// client refuses it or the waiting task is cancelled. `askChannel` asks it
    /// on ``channelHost`` meanwhile, if there is one, whose answer resolves the
    /// request as the client's does: one of them alone gets there first.
    private func ask(
        _ kind: ChatPendingRequest.Kind,
        onChannel askChannel: @escaping @Sendable (any ChatInteractionHost) async -> ChatPendingRequest.Answer?
    ) async -> ChatPendingRequest.Answer? {
        let id = UUID()
        // It starts once this waits, so it finds the request published.
        let channelTask = channelHost.map { channelHost in
            Task {
                guard !Task.isCancelled else { return }
                let answer = await askChannel(channelHost)
                resolve(id, answer: answer)
            }
        }
        let answer = await publish(kind, id: id)
        channelTask?.cancel()
        await channelTask?.value
        return answer
    }

    private func publish(_ kind: ChatPendingRequest.Kind, id: UUID) async -> ChatPendingRequest.Answer? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Already cancelled: refuse without publishing. The handler's
                // resolve below then finds nothing to resume.
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                pending[id] = PendingRequest(
                    kind: kind,
                    isUserOnly: kind.isUserOnly || !ChatRequestOrigin.allowsSessionTools,
                    continuation: continuation
                )
                reducer.addPendingRequest(ChatPendingRequest(id: id, kind: kind))
            }
        } onCancel: {
            Task { @ChatSessionActor in
                self.resolve(id, answer: nil)
            }
        }
    }
}
