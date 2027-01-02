//
//  ChatToolConsentAuthorizer.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import Synchronization
import ToolCore

/// Channel-neutral consent policy for gated tool calls.
///
/// The authorizer owns everything about consent that does not depend on the
/// transport: the "always" approvals saved in the permissions manifest, which
/// cover their request in every session and folder and on every channel, the
/// "always" rejections kept in memory for the owning session, dialog
/// serialization, and teardown invalidation. The operator interaction itself is
/// delegated to a ``ChatInteractionHost`` (terminal card, ACP `session/request_permission`, a
/// headless host that offers none).
///
/// A host with ``ChatChannelCapabilities/clientOwnedApprovals`` (ACP) decides
/// the approvals itself: the manifest is neither read nor written for its
/// requests, and an "always" it answers is kept in memory for the owning
/// session.
///
/// It does not decide which tools are gated: a request exists only because the
/// gate of the tool executor found that the call needs consent, so every request
/// is asked, whatever tool it names, unless an earlier decision covers it.
///
/// A request that only asks whether it is already approved
/// (``AgentToolAuthorizationContext/preapprovalCheck``) is answered from the
/// earlier decisions alone: no host is asked and nothing is written.
///
/// Every outcome other than an explicit approval is a refusal: callers must
/// never treat `unavailable` or `cancelled` as consent.
public actor ChatToolConsentAuthorizer {
    /// Detailed result of one authorization. Surfaces that race several
    /// consent channels (terminal and Telegram) must distinguish an explicit
    /// rejection from a channel that is unavailable or was cancelled.
    public enum AuthorizationOutcome: Sendable, Equatable {
        case allowedOnce
        case allowedAlways
        case denied
        case unavailable
        case cancelled

        public var isApproved: Bool {
            switch self {
            case .allowedOnce, .allowedAlways:
                true
            case .denied, .unavailable, .cancelled:
                false
            }
        }
    }

    private struct DialogWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let host: any ChatInteractionHost
    /// The host that asks the operator for the requests of one session, when
    /// a ``ChatSessionHost`` routes them (see ``setConsentHostResolver(_:)``).
    private nonisolated let hostResolver = Mutex<ConsentHostResolver?>(nil)
    /// Who is told that the operator is asked, by the session that asks (see
    /// ``addConsentObserver(sessionID:_:)``).
    private nonisolated let consentObservers = Mutex<[UUID: (sessionID: String, observer: ConsentObserver)]>([:])
    /// The "always" approvals that could not be saved: they last as long as the
    /// authorizer. The saved ones are read from the permissions manifest at every
    /// request, so an approval removed from the file is asked again.
    private var unsavedApprovals = AgentPermissionsManifest()
    /// The "always" approvals of the hosts that own them, by owning session.
    private var approvalsBySessionID: [String: AgentPermissionsManifest] = [:]
    private var alwaysRejectedKeys = Set<String>()
    private var rejectedKeysBySessionID: [String: Set<String>] = [:]
    private var sessionGenerations: [String: UInt64] = [:]
    private var generation: UInt64 = 0
    private var isDialogActive = false
    private var dialogWaiters: [DialogWaiter] = []
    private var cancelledDialogWaiterIDs = Set<UUID>()

    public init(host: any ChatInteractionHost) {
        self.host = host
    }

    // MARK: - Consent host

    /// Finds the host that asks the operator about `request`, or `nil` to
    /// leave it to the authorizer's own host.
    public typealias ConsentHostResolver = @Sendable (AgentToolAuthorizationRequest) -> (any ChatInteractionHost)?

    /// Installs `resolver`, consulted for every request that needs the
    /// operator: the ``ChatSessionHost`` resolves the request's session to
    /// the slot that runs it, whose host asks on the channel that drives the
    /// slot now, so the consent of a hosted session follows that channel
    /// (Telegram while it drives the slot, the channel's own host otherwise).
    /// A request the resolver does not place, and every request without a
    /// resolver, is asked on the host the authorizer was created with. The
    /// policy (cache, persisted approvals, dialog serialization)
    /// does not depend on which host asks. `nil` removes the resolver.
    public nonisolated func setConsentHostResolver(_ resolver: ConsentHostResolver?) {
        hostResolver.withLock { $0 = resolver }
    }

    /// The host that asks the operator about `request`.
    private nonisolated func consentHost(for request: AgentToolAuthorizationRequest) -> any ChatInteractionHost {
        hostResolver.withLock { $0 }?(request) ?? host
    }

    // MARK: - Consent observers

    /// Is told the name of a tool, and nothing else of the call. It returns at
    /// once, and nothing it does changes the answer.
    typealias ConsentObserver = @Sendable (_ toolName: String) -> Void

    /// Tells `observer` right before the operator is asked about a tool call of
    /// the session `sessionID` or of its sub-agents. A call that an earlier
    /// decision covers, that only asks whether one does
    /// (``AgentToolAuthorizationContext/preapprovalCheck``), or that no host can
    /// ask about is not told. Returns what removes the observer.
    nonisolated func addConsentObserver(sessionID: String, _ observer: @escaping ConsentObserver) -> UUID {
        let id = UUID()
        consentObservers.withLock { $0[id] = (sessionID, observer) }
        return id
    }

    nonisolated func removeConsentObserver(_ id: UUID) {
        consentObservers.withLock { _ = $0.removeValue(forKey: id) }
    }

    private nonisolated func announceConsent(for request: AgentToolAuthorizationRequest) {
        let sessionID = Self.ownerSessionID(for: request)
        let observers = consentObservers.withLock { observers in
            observers.values.filter { $0.sessionID == sessionID }.map(\.observer)
        }
        for observer in observers {
            observer(request.toolName)
        }
    }

    // MARK: - Authorization

    public func authorize(_ request: AgentToolAuthorizationRequest) async -> Bool {
        await authorizationOutcome(for: request).isApproved
    }

    public func authorizationOutcome(
        for request: AgentToolAuthorizationRequest
    ) async -> AuthorizationOutcome {
        if let check = AgentToolAuthorizationContext.preapprovalCheck {
            return answer(check, for: request)
        }
        let ownerSessionID = Self.ownerSessionID(for: request)
        let sessionGeneration = sessionGenerations[ownerSessionID, default: 0]
        let currentGeneration = generation
        // The host is resolved once, so the host whose capabilities are
        // checked here is the one that asks below.
        let askingHost = consentHost(for: request)
        let capabilities = askingHost.capabilities
        if let remembered = rememberedOutcome(for: request, askedWith: capabilities) {
            return remembered
        }

        guard capabilities.contains(.toolConsent) else {
            // A host that cannot ask the operator never receives a request:
            // the gated call is refused with an actionable diagnostic.
            AgentOutput.standardError.writeString(
                LocalExecPermissionPolicy.nonInteractiveConsentMessage(for: request)
            )
            return .unavailable
        }

        // Actor isolation alone does not serialize this method across the host
        // call: the actor is re-entrant while the operator's answer is awaited.
        // Hosts sharing one input surface (the terminal) explicitly queue
        // dialogs so concurrent tool calls can never install multiple readers
        // on the same TTY or fight over panel focus.
        var holdsDialogSlot = false
        defer {
            if holdsDialogSlot {
                releaseDialogSlot()
            }
        }
        if capabilities.contains(.serialConsentDialogs) {
            guard await acquireDialogSlot() else {
                return Task.isCancelled ? .cancelled : .unavailable
            }
            holdsDialogSlot = true
            guard !Task.isCancelled else {
                return .cancelled
            }

            // Teardown while queued must not restore cached permissions or
            // surface a dialog for a gone session.
            guard isCurrent(
                ownerSessionID: ownerSessionID,
                sessionGeneration: sessionGeneration,
                generation: currentGeneration
            ) else {
                return .cancelled
            }
            // A request ahead of us may have chosen Always while this request
            // was queued, so avoid presenting a now-redundant dialog.
            if let remembered = rememberedOutcome(for: request, askedWith: capabilities) {
                return remembered
            }
        }

        if !Task.isCancelled {
            announceConsent(for: request)
        }
        guard let decision = await askingHost.requestToolConsent(request) else {
            return Task.isCancelled ? .cancelled : .unavailable
        }

        // Reentrancy during the dialog must not resurrect consent after teardown.
        guard !Task.isCancelled,
              isCurrent(
                ownerSessionID: ownerSessionID,
                sessionGeneration: sessionGeneration,
                generation: currentGeneration
              ) else {
            return .cancelled
        }
        // A concurrent dialog may have rejected this same request while we waited.
        let rejectionKey = Self.rejectionKey(for: request)
        if alwaysRejectedKeys.contains(rejectionKey) {
            return .denied
        }

        switch decision {
        case .allowOnce:
            return .allowedOnce
        case .allowAlways:
            // The capabilities are read again: a request that moved to another
            // channel while it waited is saved only when neither owns it.
            if capabilities.union(askingHost.capabilities).contains(.clientOwnedApprovals) {
                if let sessionID = ownerSessionID.nilIfBlank {
                    approvalsBySessionID[sessionID] = LocalExecPermissionPolicy.adding(
                        request,
                        to: approvalsBySessionID[sessionID] ?? AgentPermissionsManifest()
                    )
                }
                return .allowedAlways
            }
            do {
                try LocalExecPermissionPolicy.saveAlwaysAllowed(request)
            } catch {
                unsavedApprovals = LocalExecPermissionPolicy.adding(request, to: unsavedApprovals)
                ZenLogger.warning(
                    .diagnostics,
                    "Failed to save an \"always\" approval: \(error.localizedDescription)"
                )
            }
            return .allowedAlways
        case .denyOnce:
            return .denied
        case .denyAlways:
            alwaysRejectedKeys.insert(rejectionKey)
            if let sessionID = ownerSessionID.nilIfBlank {
                rejectedKeysBySessionID[sessionID, default: []].insert(rejectionKey)
            }
            return .denied
        }
    }

    /// Authorizes a request without ever involving the host.
    ///
    /// Headless callers honor the remembered decisions, but a new
    /// request has no operator available to answer: it is refused with an
    /// actionable diagnostic.
    public func nonInteractiveOutcome(
        for request: AgentToolAuthorizationRequest
    ) -> AuthorizationOutcome {
        if let check = AgentToolAuthorizationContext.preapprovalCheck {
            return answer(check, for: request)
        }
        if let remembered = rememberedOutcome(for: request, askedWith: consentHost(for: request).capabilities) {
            return remembered
        }
        AgentOutput.standardError.writeString(
            LocalExecPermissionPolicy.nonInteractiveConsentMessage(for: request)
        )
        return .unavailable
    }

    /// Answers `check` with the earlier decision on `request`: a remembered
    /// rejection is as good as none.
    private func answer(
        _ check: AgentToolPreapprovalCheck,
        for request: AgentToolAuthorizationRequest
    ) -> AuthorizationOutcome {
        let remembered = rememberedOutcome(for: request, askedWith: consentHost(for: request).capabilities)
        check.answer(isApproved: remembered?.isApproved == true)
        return remembered ?? .unavailable
    }

    /// Returns `true` when this request needs no dialog because a previous
    /// approval already covers it.
    ///
    /// A channel that presents the session elsewhere (Telegram) uses this to
    /// avoid announcing a consent step that will never be presented. A remembered
    /// rejection is deliberately not "already authorized".
    public func isAlreadyAuthorized(_ request: AgentToolAuthorizationRequest) -> Bool {
        rememberedOutcome(for: request, askedWith: consentHost(for: request).capabilities)?.isApproved == true
    }

    // MARK: - Lifecycle

    /// Drops the "always" decisions of one session and invalidates its dialogs
    /// that are still awaiting an answer. The saved approvals belong to no
    /// session.
    public func removeCachedDecisions(sessionID: String) {
        sessionGenerations[sessionID, default: 0] &+= 1
        approvalsBySessionID.removeValue(forKey: sessionID)
        guard let keys = rejectedKeysBySessionID.removeValue(forKey: sessionID) else {
            return
        }
        alwaysRejectedKeys.subtract(keys)
    }

    /// Drops every in-memory decision and invalidates all dialogs that are
    /// still awaiting an answer. The saved approvals stay.
    public func removeAllCachedDecisions() {
        generation &+= 1
        sessionGenerations.removeAll()
        unsavedApprovals = AgentPermissionsManifest()
        approvalsBySessionID.removeAll()
        alwaysRejectedKeys.removeAll()
        rejectedKeysBySessionID.removeAll()
    }

    // MARK: - Remembered decisions

    /// The decision an earlier "always" already gives, or `nil` when the
    /// operator must be asked. `capabilities` are those of the host that would
    /// ask: when it owns the approvals, only the ones it gave to the session
    /// count.
    private func rememberedOutcome(
        for request: AgentToolAuthorizationRequest,
        askedWith capabilities: ChatChannelCapabilities
    ) -> AuthorizationOutcome? {
        if alwaysRejectedKeys.contains(Self.rejectionKey(for: request)) {
            return .denied
        }
        let isAllowed = if capabilities.contains(.clientOwnedApprovals) {
            approvalsBySessionID[Self.ownerSessionID(for: request)].map {
                LocalExecPermissionPolicy.isCovered(request, by: [$0])
            } ?? false
        } else {
            LocalExecPermissionPolicy.isAlwaysAllowed(request, unsaved: unsavedApprovals)
        }
        return isAllowed ? .allowedAlways : nil
    }

    /// What an "always" rejection covers: the request in its session, folder,
    /// and agent. A `local.exec` command is told by its executables.
    static func rejectionKey(for request: AgentToolAuthorizationRequest) -> String {
        let identity = switch LocalExecPermissionPolicy.alwaysGrant(for: request) {
        case let .executables(identities): lengthPrefixedComponents(identities)
        case let .operation(operation): operation.command
        }
        var components = [request.sessionID ?? "", request.toolName, request.workingDirectory, identity]
        if let delegated = request.delegatedIdentity {
            components += [delegated.rootSessionID, delegated.agentID]
        }
        return lengthPrefixedComponents(components)
    }

    private static func lengthPrefixedComponents(_ components: [String]) -> String {
        "\(components.count):" + components.map {
            "\($0.utf8.count):\($0)"
        }.joined()
    }

    private static func ownerSessionID(for request: AgentToolAuthorizationRequest) -> String {
        request.delegatedIdentity?.rootSessionID ?? request.sessionID ?? ""
    }

    private func isCurrent(
        ownerSessionID: String,
        sessionGeneration: UInt64,
        generation currentGeneration: UInt64
    ) -> Bool {
        generation == currentGeneration
            && sessionGenerations[ownerSessionID, default: 0] == sessionGeneration
    }

    // MARK: - Dialog queue

    private func acquireDialogSlot() async -> Bool {
        guard !Task.isCancelled else {
            return false
        }
        guard isDialogActive else {
            isDialogActive = true
            return true
        }

        let waiterID = UUID()
        let acquired = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || cancelledDialogWaiterIDs.remove(waiterID) != nil {
                    continuation.resume(returning: false)
                } else {
                    dialogWaiters.append(
                        DialogWaiter(id: waiterID, continuation: continuation)
                    )
                }
            }
        } onCancel: {
            Task(name: "tool consent dialog cancellation") {
                await self.cancelDialogWaiter(id: waiterID)
            }
        }

        guard acquired, !Task.isCancelled else {
            cancelledDialogWaiterIDs.remove(waiterID)
            if acquired {
                // Ownership may already have been handed to this waiter just as
                // it was cancelled; pass the slot on instead of stranding it.
                releaseDialogSlot()
            }
            return false
        }
        return true
    }

    private func releaseDialogSlot() {
        guard !dialogWaiters.isEmpty else {
            isDialogActive = false
            return
        }
        dialogWaiters.removeFirst().continuation.resume(returning: true)
    }

    private func cancelDialogWaiter(id: UUID) {
        if let index = dialogWaiters.firstIndex(where: { $0.id == id }) {
            dialogWaiters.remove(at: index).continuation.resume(returning: false)
        } else {
            // Cancellation can race ahead of continuation registration.
            cancelledDialogWaiterIDs.insert(id)
        }
    }
}
