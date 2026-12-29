//
//  ChatGPTSubscriptionGenerationClient.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import Synchronization
import ToolCore
#if canImport(os)
import os
#endif

public actor ChatGPTSubscriptionGenerationClient: LeasedSessionRuntimeBackend {
    struct AgentSession {
        let id: String
        let cwd: String
        var systemPrompt: String?
        let cacheKey: String?
        var messages: [[String: Any]]
        var allowedToolNames: Set<String>?
        var thinkingSelection: AgentThinkingSelection?
        var preserveThinking: Bool
        var continuation: ChatGPTSubscriptionContinuationState?
        var chatGPTSessionID: String?
    }

    struct RequestConfiguration {
        let modelID: String?
        let workingDirectory: String
        let systemPrompt: String
        let sessionKey: String
        let connectionScopeID: String?
        let history: [AgentRuntimeMessage]
        let allowedToolNames: Set<String>?
        let thinkingSelection: AgentThinkingSelection?
        let appMode: Bool
        let subscriptionAccountID: UUID?
    }

    struct SessionIdentity: Codable, Hashable, Sendable {
        private struct PersistenceRepresentation {
            let sessionKey: String
            let modelID: String
            let workingDirectory: String
            let systemPrompt: String
            let toolSelection: String?
            let appMode: Bool
            let connectionScopeID: String?

            init(identity: SessionIdentity) {
                sessionKey = identity.sessionKey.precomposedStringWithCanonicalMapping
                modelID = identity.modelID.precomposedStringWithCanonicalMapping
                workingDirectory = identity.workingDirectory
                    .precomposedStringWithCanonicalMapping
                systemPrompt = identity.systemPrompt.precomposedStringWithCanonicalMapping
                toolSelection = identity.toolSelection?
                    .precomposedStringWithCanonicalMapping
                appMode = identity.appMode
                connectionScopeID = identity.connectionScopeID?
                    .precomposedStringWithCanonicalMapping
            }
        }

        private static let promptCachePersistenceKeyPrefix = "sha256:"

        let sessionKey: String
        let modelID: String
        let workingDirectory: String
        let systemPrompt: String
        let toolSelection: String?
        let appMode: Bool
        let connectionScopeID: String?
        /// `nil` for the primary account and the environment credentials.
        let subscriptionAccountID: UUID?

        init(configuration: RequestConfiguration) {
            let key = configuration.sessionKey
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let model = RemoteSubscriptionModelID.selectionID(
                forModelID: RemoteSubscriptionModelID.modelID(fromLLMID: configuration.modelID, prefix: "chatgpt"), prefix: "chatgpt"
            )
                .trimmingCharacters(in: .whitespacesAndNewlines)

            sessionKey = key.isEmpty ? "default" : key
            modelID = model
            workingDirectory = ""
            systemPrompt = configuration.systemPrompt
            toolSelection = Self.toolSelectionSignature(
                configuration.allowedToolNames
            )
            appMode = configuration.appMode
            connectionScopeID = configuration.connectionScopeID?.nilIfBlank
            subscriptionAccountID = configuration.subscriptionAccountID
        }

        init?(storageKey: String) {
            guard let data = Data(base64Encoded: storageKey),
                  let value = try? JSONDecoder().decode(Self.self, from: data) else {
                return nil
            }
            self = value
        }

        /// Compact, privacy-preserving key used only for persistence.
        ///
        /// The reversible Base64 JSON identity read by `init?(storageKey:)` is
        /// only a legacy format: it embeds the full system prompt and can be
        /// tens of kilobytes long. Persisting hundreds of those keys in
        /// `UserDefaults` crosses macOS's 4 MiB preference limit. Hashing a
        /// canonical fixed-field encoding preserves the exact cache identity
        /// while keeping every on-disk key a fixed size and avoiding prompt
        /// text in the preferences plist.
        var promptCachePersistenceKey: String {
            return Self.promptCachePersistenceKeyPrefix
            + promptCacheIdentityData.sha256Hex()
        }

        static func isPromptCachePersistenceKey(_ value: String) -> Bool {
            guard value.hasPrefix(promptCachePersistenceKeyPrefix) else {
                return false
            }
            let digestBytes = value.dropFirst(promptCachePersistenceKeyPrefix.count).utf8
            return digestBytes.count == 64 && digestBytes.allSatisfy { byte in
                (48...57).contains(byte) || (97...102).contains(byte)
            }
        }

        /// Stable binary encoding for the persisted digest. Length prefixes and
        /// optional-value markers avoid delimiter ambiguity, while NFC brings
        /// canonically equivalent Swift strings to identical bytes.
        private var promptCacheIdentityData: Data {
            let representation = PersistenceRepresentation(identity: self)
            var data = Data("ZenCODE.prompt-cache-identity.v3".utf8)
            Self.append(representation.sessionKey, to: &data)
            Self.append(representation.modelID, to: &data)
            Self.append(representation.workingDirectory, to: &data)
            Self.append(representation.systemPrompt, to: &data)
            Self.append(representation.toolSelection, to: &data)
            data.append(representation.appMode ? 1 : 0)
            Self.append(representation.connectionScopeID, to: &data)
            // Only an account other than the primary one adds a field: the
            // identities of the primary account and of the environment
            // credentials keep their bytes, and so their warm prompt caches.
            if let subscriptionAccountID {
                Self.append(subscriptionAccountID.uuidString, to: &data)
            }
            return data
        }

        private static func append(_ value: String, to data: inout Data) {
            let bytes = Data(value.utf8)
            var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(bytes)
        }

        private static func append(_ value: String?, to data: inout Data) {
            guard let value else {
                data.append(0)
                return
            }
            data.append(1)
            append(value, to: &data)
        }

        private static func toolSelectionSignature(_ allowedToolNames: Set<String>?) -> String? {
            guard let allowedToolNames else {
                return nil
            }

            let names = Set(allowedToolNames.map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            })
            .filter { !$0.isEmpty }
            .sorted()
            guard !names.isEmpty else {
                return "tools:none"
            }
            return "tools:\(names.joined(separator: "\u{1e}"))"
        }
    }

    // Keep the existing storage key so installed sessions retain their warm
    // prompt-cache identity after this state is separated from transport IDs.
    static let promptCacheKeyStoreUserDefaultsKey =
        "ChatGPTSubscriptionGenerationClient.sessionIDsByIdentity.v1"
    static let maximumStoredPromptCacheKeyCount = 256
    static let maximumStoredPromptCacheValueByteCount = 256
    static let promptCachePersistenceLock = Mutex<Void>(())
    static let compactionReserveTokenCount = 20_000

    let configuration: AgentRuntimeConfiguration
    /// The ChatGPT account this backend uses (`nil`: the primary account),
    /// resolved once when the backend is created: every turn, round, and retry
    /// loads and renews the credentials of this account only.
    public let subscriptionAccountID: UUID?
    /// The account the remote state of this backend belongs to (prompt-cache
    /// identity, response ids, encrypted reasoning): `nil` for the primary
    /// account and the environment credentials, which keep the state they
    /// had before accounts existed.
    var replayAccountID: UUID? {
        subscriptionAccountID == AgentSubscriptionAccountsManifest.primaryAccountID ? nil : subscriptionAccountID
    }
    let toolExecutor: DirectToolExecutor
    let webSocketPool: ChatGPTSubscriptionWebSocketPool
    let ownsWebSocketPool: Bool
    let connectionScopeID: String?
    /// Delegated backends receive a connection scope from the sub-agent factory.
    /// They stay on HTTP/SSE so parallel, reusable agents cannot accumulate an
    /// uncoordinated set of long-lived Responses WebSockets. The unscoped root
    /// backend remains WebSocket-preferred.
    var usesDelegatedHTTPStreamingTransport: Bool {
        connectionScopeID != nil
    }
    var sessions: [String: AgentSession] = [:]
    var sessionGenerations: [String: UInt64] = [:]
    var nextSessionGeneration: UInt64 = 0
    var promptCacheKeysByIdentity: [SessionIdentity: String] = [:]
    var storedPromptCacheKeysByIdentity =
        ChatGPTSubscriptionGenerationClient.loadStoredPromptCacheKeys()

    public init(
        configuration: AgentRuntimeConfiguration,
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        webSocketPool: ChatGPTSubscriptionWebSocketPool? = nil,
        connectionScopeID: String? = nil,
        swiftFeatureRuntime: SwiftFeatureRuntime? = nil,
        sharedChat: AgentSharedChat? = nil,
        sharedChatSenderID: String? = nil,
        sharedChatRootSessionID: String? = nil,
        subAgentContextualBackendFactory: DirectSubAgentContextualBackendFactory? = nil,
        subscriptionAccountID: UUID? = nil
    ) {
        self.configuration = configuration
        self.subscriptionAccountID = subscriptionAccountID
        self.webSocketPool = webSocketPool ?? ChatGPTSubscriptionWebSocketPool()
        ownsWebSocketPool = webSocketPool == nil
        self.connectionScopeID = connectionScopeID?.nilIfBlank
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
                modelID: configuration.modelID,
                isSubAgent: sharedChatSenderID != nil
            ),
            subAgentContextualBackendFactory: subAgentContextualBackendFactory
                ?? DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        // Every request can carry the latest frame of the screen share.
        RemoteGenerationClient.declareScreenDelivery(.imagePerRequest, toolExecutor: toolExecutor)
    }

    /// Fences transport fallback state to one installed incarnation of a
    /// logical session. Reusing the same public session ID after close/recreate
    /// cannot inherit a late fallback activation from the previous request.
    static func httpFallbackScopeID(
        sessionID: String,
        generation: UInt64
    ) -> String {
        "\(sessionID)\u{1f}\(generation)"
    }

    static func httpFallbackScopeID(for lease: SessionLease) -> String {
        httpFallbackScopeID(
            sessionID: lease.id,
            generation: lease.generation
        )
    }

    func installSession(_ session: AgentSession, id: String) {
        nextSessionGeneration &+= 1
        sessionGenerations[id] = nextSessionGeneration
        sessions[id] = session
    }

    func invalidateSession(id: String) -> AgentSession? {
        nextSessionGeneration &+= 1
        sessionGenerations[id] = nextSessionGeneration
        return sessions.removeValue(forKey: id)
    }
}

extension ChatGPTSubscriptionGenerationClient.AgentSession: LeasedRuntimeSession {
    var workingDirectoryURL: URL { URL(fileURLWithPath: cwd) }
}
