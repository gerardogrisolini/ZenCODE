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
/// transport: which tools are gated, the consent cache key, in-memory
/// "always" decisions scoped to the owning session, persisted `local.exec`
/// approvals, dialog serialization, and teardown invalidation. The operator
/// interaction itself is delegated to a ``ChatInteractionHost`` (terminal
/// card, ACP `session/request_permission`, a headless host that offers none).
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

    private struct CacheKeys {
        let ownerSessionID: String
        let request: String
        let executables: [(identity: String, key: String)]
    }

    /// Tool names this authorizer gates: shell commands plus the destructive
    /// direct tools. Everything else is pre-approved by tool selection.
    public static let gatedToolNames: Set<String> =
        DirectToolExecutor.destructiveGatedToolNames.union(["local.exec"])

    private let host: any ChatInteractionHost
    /// The host that asks the operator for the requests of one session, when
    /// a ``ChatSessionHost`` routes them (see ``setConsentHostResolver(_:)``).
    private nonisolated let hostResolver = Mutex<ConsentHostResolver?>(nil)
    private var alwaysAllowedKeys = Set<String>()
    private var alwaysRejectedKeys = Set<String>()
    private var decisionKeysBySessionID: [String: Set<String>] = [:]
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
    /// policy (gated tools, cache, persisted approvals, dialog serialization)
    /// does not depend on which host asks. `nil` removes the resolver.
    public nonisolated func setConsentHostResolver(_ resolver: ConsentHostResolver?) {
        hostResolver.withLock { $0 = resolver }
    }

    /// The host that asks the operator about `request`.
    private nonisolated func consentHost(for request: AgentToolAuthorizationRequest) -> any ChatInteractionHost {
        hostResolver.withLock { $0 }?(request) ?? host
    }

    // MARK: - Authorization

    public func authorize(_ request: AgentToolAuthorizationRequest) async -> Bool {
        await authorizationOutcome(for: request).isApproved
    }

    public func authorizationOutcome(
        for request: AgentToolAuthorizationRequest
    ) async -> AuthorizationOutcome {
        guard Self.gatedToolNames.contains(request.toolName) else {
            return .allowedOnce
        }

        let cacheKeys = Self.cacheKeys(for: request)
        let ownerSessionID = cacheKeys.ownerSessionID
        let sessionGeneration = sessionGenerations[ownerSessionID, default: 0]
        let currentGeneration = generation
        if let cached = cachedOutcome(for: cacheKeys) {
            return cached
        }

        // The host is resolved once, so the host whose capabilities are
        // checked here is the one that asks below.
        let askingHost = consentHost(for: request)
        let capabilities = askingHost.capabilities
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
            if let cached = cachedOutcome(for: cacheKeys) {
                return cached
            }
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
        if alwaysRejectedKeys.contains(cacheKeys.request) {
            return .denied
        }

        switch decision {
        case .allowOnce:
            return .allowedOnce
        case .allowAlways:
            let keys = cacheKeys.executables.isEmpty
                ? [cacheKeys.request]
                : cacheKeys.executables.map { $0.key }
            rememberAllowedKeys(keys, for: ownerSessionID)
            // Only shell command identities are persisted across sessions;
            // every other approval lives in memory for the owning session.
            if request.toolName == "local.exec" {
                LocalExecPermissionPolicy.persistAllowedCommand(request.command)
            }
            return .allowedAlways
        case .denyOnce:
            return .denied
        case .denyAlways:
            alwaysRejectedKeys.insert(cacheKeys.request)
            remember(cacheKeys: [cacheKeys.request], for: ownerSessionID)
            return .denied
        }
    }

    /// Authorizes a request without ever involving the host.
    ///
    /// Headless callers must retain cached and persisted approvals plus
    /// pre-approved tools, but a new gated request has no operator available to
    /// answer: it is refused with an actionable diagnostic.
    public func nonInteractiveOutcome(
        for request: AgentToolAuthorizationRequest
    ) -> AuthorizationOutcome {
        guard Self.gatedToolNames.contains(request.toolName) else {
            return .allowedOnce
        }
        if let cached = cachedOutcome(for: Self.cacheKeys(for: request)) {
            return cached
        }
        AgentOutput.standardError.writeString(
            LocalExecPermissionPolicy.nonInteractiveConsentMessage(for: request)
        )
        return .unavailable
    }

    /// Returns `true` when this request needs no dialog and is approved: either
    /// the tool is not gated, or a previous approval already covers it.
    ///
    /// A channel that presents the session elsewhere (Telegram) uses this to
    /// avoid announcing a consent step that will never be presented. A remembered
    /// rejection is deliberately not "already authorized".
    public func isAlreadyAuthorized(_ request: AgentToolAuthorizationRequest) -> Bool {
        guard Self.gatedToolNames.contains(request.toolName) else {
            return true
        }
        return cachedOutcome(for: Self.cacheKeys(for: request))?.isApproved == true
    }

    // MARK: - Cache lifecycle

    /// Drops the in-memory decisions owned by one session and invalidates its
    /// dialogs that are still awaiting an answer.
    public func removeCachedDecisions(sessionID: String) {
        sessionGenerations[sessionID, default: 0] &+= 1
        guard let keys = decisionKeysBySessionID.removeValue(forKey: sessionID) else {
            return
        }
        alwaysAllowedKeys.subtract(keys)
        alwaysRejectedKeys.subtract(keys)
    }

    /// Drops every in-memory decision and invalidates all dialogs that are
    /// still awaiting an answer.
    public func removeAllCachedDecisions() {
        generation &+= 1
        sessionGenerations.removeAll()
        alwaysAllowedKeys.removeAll()
        alwaysRejectedKeys.removeAll()
        decisionKeysBySessionID.removeAll()
    }

    func cachedDecisionCount(sessionID: String) -> Int {
        decisionKeysBySessionID[sessionID]?.count ?? 0
    }

    // MARK: - Cache keys

    private static func cacheKeys(for request: AgentToolAuthorizationRequest) -> CacheKeys {
        let identities = localExecCommandIdentities(for: request)
        let requestKey = permissionCacheKeyValue(
            for: request,
            commandIdentity: permissionCacheCommandIdentity(for: request.command, identities: identities)
        )
        let executables: [(identity: String, key: String)]
        if identities.contains(where: LocalExecCommandParser.isNonPersistableIdentity) {
            // An incomplete inventory can only reuse an approval for the
            // exact command; it cannot grant executable-level cache entries.
            executables = []
        } else {
            executables = identities.map { identity in
                let key = permissionCacheKeyValue(for: request, commandIdentity: identity)
                // Disjoint from request keys, which start with a component count.
                return (identity, "executable:\(key)")
            }
        }
        return CacheKeys(
            ownerSessionID: ownerSessionID(for: request),
            request: requestKey,
            executables: executables
        )
    }

    static func permissionCacheKeyValue(for request: AgentToolAuthorizationRequest) -> String {
        permissionCacheKeyValue(for: request, commandIdentity: permissionCacheCommandIdentity(for: request))
    }

    private static func permissionCacheKeyValue(
        for request: AgentToolAuthorizationRequest,
        commandIdentity: String
    ) -> String {
        let components = [
            request.sessionID ?? "",
            request.toolName,
            request.workingDirectory,
            commandIdentity
        ]
        guard let identity = request.delegatedIdentity else {
            return lengthPrefixedComponents(components)
        }
        return lengthPrefixedComponents(components + [identity.rootSessionID, identity.agentID])
    }

    static func permissionCacheCommandIdentity(
        for request: AgentToolAuthorizationRequest
    ) -> String {
        permissionCacheCommandIdentity(for: request.command, identities: localExecCommandIdentities(for: request))
    }

    private static func localExecCommandIdentities(for request: AgentToolAuthorizationRequest) -> [String] {
        guard request.toolName == "local.exec" else { return [] }
        return LocalExecPermissionPolicy.persistedCommandPermissionIdentities(for: request.command)
    }

    private static func permissionCacheCommandIdentity(for command: String, identities: [String]) -> String {
        guard !identities.isEmpty else {
            return command
        }
        return lengthPrefixedComponents(
            LocalExecPermissionPolicy.localExecPermissionCacheIdentities(for: command, identities: identities)
        )
    }

    private static func lengthPrefixedComponents(_ components: [String]) -> String {
        "\(components.count):" + components.map {
            "\($0.utf8.count):\($0)"
        }.joined()
    }

    private static func ownerSessionID(for request: AgentToolAuthorizationRequest) -> String {
        request.delegatedIdentity?.rootSessionID ?? request.sessionID ?? ""
    }

    // MARK: - Decision bookkeeping

    private func cachedOutcome(for cacheKeys: CacheKeys) -> AuthorizationOutcome? {
        if alwaysRejectedKeys.contains(cacheKeys.request) {
            return .denied
        }
        // Non-shell tools and shell fallbacks have only request-level keys;
        // a shell request with no candidates does not get a vacuous approval.
        guard !cacheKeys.executables.isEmpty else {
            return alwaysAllowedKeys.contains(cacheKeys.request) ? .allowedAlways : nil
        }
        let missing = cacheKeys.executables.filter { !alwaysAllowedKeys.contains($0.key) }
        if missing.isEmpty {
            return .allowedAlways
        }
        // Check all uncached identities against one manifest snapshot.
        guard LocalExecPermissionPolicy.areCommandIdentitiesPersistentlyAllowed(missing.map { $0.identity }) else {
            return nil
        }
        rememberAllowedKeys(missing.map { $0.key }, for: cacheKeys.ownerSessionID)
        return .allowedAlways
    }

    private func isCurrent(
        ownerSessionID: String,
        sessionGeneration: UInt64,
        generation currentGeneration: UInt64
    ) -> Bool {
        generation == currentGeneration
            && sessionGenerations[ownerSessionID, default: 0] == sessionGeneration
    }

    private func rememberAllowedKeys(_ keys: [String], for ownerSessionID: String) {
        alwaysAllowedKeys.formUnion(keys)
        remember(cacheKeys: keys, for: ownerSessionID)
    }

    private func remember(cacheKeys: [String], for rawSessionID: String) {
        guard let sessionID = rawSessionID.nilIfBlank else { return }
        decisionKeysBySessionID[sessionID, default: []].formUnion(cacheKeys)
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
