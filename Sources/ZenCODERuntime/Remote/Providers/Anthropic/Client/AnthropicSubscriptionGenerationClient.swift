//
//  AnthropicSubscriptionGenerationClient.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 10/06/26.
//

import Foundation

public actor AnthropicSubscriptionGenerationClient: LeasedSessionRuntimeBackend {
    public struct AgentSession {
        public let id: String
        public let cwd: URL
        public var systemPrompt: String?
        public let cacheKey: String?
        public var allowedToolNames: Set<String>?
        public var thinkingSelection: AgentThinkingSelection?
        public var preserveThinking: Bool
        /// A preflight budget can be impossible even for a tiny history. The
        /// diagnostic is useful once per user turn, but a context-limit retry
        /// rebuilds the request and must not emit it again.
        var didReportUnsatisfiableBudget = false
        public var messages: [[String: Any]]
    }

    static let apiBaseURL = URL(string: "https://api.anthropic.com/v1")!
    static let claudeCodeVersion = "2.1.302"
    static let claudeCodeBetaHeader = "claude-code-20250219"
    static let oauthBetaHeader = "oauth-2025-04-20"
    static let longContextBetaHeader = "context-1m-2025-08-07"
    static let contextManagementBetaHeader = "context-management-2025-06-27"
    static let effortBetaHeader = "effort-2025-11-24"
    static let promptCachingScopeBetaHeader = "prompt-caching-scope-2026-01-05"
    static let interleavedThinkingBetaHeader = "interleaved-thinking-2025-05-14"
    static let extendedCacheTTLHeader = "extended-cache-ttl-2025-04-11"
    static let minimumOutputTokensForThinking = 1_024

    public let configuration: AgentRuntimeConfiguration
    public let provider: AgentRemoteProvider
    /// Explicit persisted capability declaration; missing metadata enables no thinking.
    let thinkingOptions: [AgentThinkingSelection]?
    var catalogThinkingMode: String? {
        configuration.generationParameterOverrides.subscriptionThinkingMode
    }
    /// Shared NIO HTTP/SSE transport for Anthropic message generation.
    public let transport: RemoteTransportCore
    let ownsTransport: Bool
    public let toolExecutor: DirectToolExecutor
    /// Session dictionaries contain non-Sendable JSON bridge values. Export
    /// only `AgentRuntimeSessionSnapshot` through `snapshotSession(id:)`.
    var sessions: [String: AgentSession] = [:] {
        didSet { sessionsRevision &+= 1 }
    }
    /// Advanced by every write to `sessions`, whatever the session: an
    /// unchanged revision proves that no session changed in between. A round
    /// reuses its measurement of the history on that proof only.
    private(set) var sessionsRevision: UInt64 = 0
    var sessionGenerations: [String: UInt64] = [:]
    /// Non-conversation tokens (tool catalogue, provider system blocks) and
    /// the provider's per-conversation inflation rate, measured on the last
    /// request of each session so compaction can reserve what it is unable to
    /// remove. Invalidated by every lifecycle change that can move either.
    var sessionRequestOverhead: [String: SubscriptionCompactionSupport.RequestOverhead] = [:]
    private var nextSessionGeneration: UInt64 = 0
    let messagesEndpointURLOverride: URL?
    /// The Claude account this backend uses (`nil`: the primary account),
    /// resolved once when the backend is created: every turn, round, and retry
    /// loads and renews the credentials of this account only.
    public let subscriptionAccountID: UUID?
    /// Loads credentials at the start of every tool round, renewing them when
    /// they are inside the expiry margin. Injectable so deterministic tests can
    /// exercise mid-turn recovery without the persisted manifest.
    var credentialsLoader: @Sendable () async throws -> AnthropicSubscriptionCredentials
    /// Forces a token refresh after the service rejected the access token
    /// (HTTP 401/403) even though the local expiry window still looked valid.
    var credentialsRefresher: @Sendable (AnthropicSubscriptionCredentials) async throws -> AnthropicSubscriptionCredentials

    func setCredentialProviders(
        load: @escaping @Sendable () async throws -> AnthropicSubscriptionCredentials,
        refresh: @escaping @Sendable (AnthropicSubscriptionCredentials) async throws -> AnthropicSubscriptionCredentials
    ) {
        credentialsLoader = load
        credentialsRefresher = refresh
    }

    public init(
        configuration: AgentRuntimeConfiguration,
        provider: AgentRemoteProvider,
        thinkingOptions: [AgentThinkingSelection]? = nil,
        transport: RemoteTransportCore? = nil,
        /// A controlled final messages endpoint override for deterministic
        /// loopback tests and embedding boundaries.
        messagesEndpointURLOverride: URL? = nil,
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        swiftFeatureRuntime: SwiftFeatureRuntime? = nil,
        sharedChat: AgentSharedChat? = nil,
        sharedChatSenderID: String? = nil,
        sharedChatRootSessionID: String? = nil,
        subAgentContextualBackendFactory: DirectSubAgentContextualBackendFactory? = nil,
        subscriptionAccountID: UUID? = nil
    ) {
        self.configuration = configuration
        self.provider = provider
        self.thinkingOptions = thinkingOptions
        self.subscriptionAccountID = subscriptionAccountID
        credentialsLoader = {
            try await AnthropicSubscriptionAuthService.loadValidCredentials(accountID: subscriptionAccountID)
        }
        credentialsRefresher = {
            try await AnthropicSubscriptionAuthService.refresh(credentials: $0, accountID: subscriptionAccountID)
        }
        let resolvedTransport = transport ?? RemoteTransportCore()
        self.transport = resolvedTransport
        ownsTransport = transport == nil
        self.messagesEndpointURLOverride = messagesEndpointURLOverride
        self.toolExecutor = DirectToolExecutor(
            authorizationHandler: configuration.toolAuthorizationHandler,
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime ?? SwiftFeatureRuntime(),
            preferredWorkspaceRootURL: configuration.workingDirectory,
            sharedChat: sharedChat,
            sharedChatSenderID: sharedChatSenderID,
            sharedChatRootSessionID: sharedChatRootSessionID,
            toolCallHistory: configuration.toolCallHistory,
            execJobRegistry: configuration.execJobRegistry,
            sessionToolHost: configuration.sessionToolHost,
            toolExecutionContext: configuration.toolExecutionContext(
                modelID: configuration.modelID ?? provider.modelID,
                isSubAgent: sharedChatSenderID != nil
            ),
            subAgentContextualBackendFactory: subAgentContextualBackendFactory
                ?? DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        // Every request can carry the latest frame of the screen share.
        RemoteGenerationClient.declareScreenDelivery(.imagePerRequest, toolExecutor: toolExecutor)
    }

    func installSession(_ session: AgentSession, id: String) {
        nextSessionGeneration &+= 1
        sessionGenerations[id] = nextSessionGeneration
        sessions[id] = session
        sessionRequestOverhead.removeValue(forKey: id)
    }

    func invalidateSession(id: String) {
        nextSessionGeneration &+= 1
        sessionGenerations[id] = nextSessionGeneration
        sessions.removeValue(forKey: id)
        sessionRequestOverhead.removeValue(forKey: id)
    }

    /// A session mutation may append user, assistant, or tool wire content.
    /// The cached request rate is content-dependent, so favour correctness
    /// over attempting to infer which mutation leaves it unchanged. Static
    /// provider overhead is measured again with the next wire payload.
    func sessionDidMutate(id: String) {
        sessionRequestOverhead.removeValue(forKey: id)
    }
}

extension AnthropicSubscriptionGenerationClient.AgentSession: LeasedRuntimeSession {
    var workingDirectoryURL: URL { cwd }
}
