//
//  ToolOutputSecretFilter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  Keeps the API keys and tokens of ZenCODE out of what a tool returns.
//

import Foundation
import Synchronization

/// The secrets of ZenCODE that must not reach a model in the output of a tool.
///
/// The local file tools refuse the files that hold them (`LocalProtectedFiles`);
/// a shell command, a feature, or an MCP server can still read them.
/// ``DirectToolExecutor`` therefore replaces them in every result it builds.
///
/// Only exact values and their usual encodings are replaced
/// (``ToolOutputSecretMatcher``): a command that transforms a secret in another
/// way, or prints a part of it, is not stopped.
final class ToolOutputSecretFilter: Sendable {
    /// The secrets in use now; `nil` when they cannot be read, and the ones known
    /// until then stay.
    typealias Source = @Sendable () -> [String]?

    /// The filter of every executor, with the secrets of the settings and of the
    /// environment. It is one for the process, so what one session learned of a
    /// renewed token holds for the others and for the agents they delegate to.
    static let live = ToolOutputSecretFilter(
        constantSecrets: environmentSecrets(in: ProcessInfo.processInfo.environment)
    ) {
        AgentSettingsManifestStore.load()?.toolOutputSecrets
    }

    /// The variables ZenCODE takes a key or a token from. The commands and the
    /// features it starts inherit them, and must: only what they print is
    /// filtered. A variable that is read for a new secret must be added here.
    static let environmentKeys = [
        // The subscriptions.
        "ANTHROPIC_OAUTH_TOKEN", "ANTHROPIC_ACCESS_TOKEN",
        "ANTHROPIC_OAUTH_REFRESH_TOKEN", "ANTHROPIC_REFRESH_TOKEN",
        "CHATGPT_ACCESS_TOKEN", "CHATGPT_REFRESH_TOKEN",
        // The bundled features: GitHub, GitLab, and Jira.
        "ZENCODE_GITHUB_TOKEN", "GH_TOKEN", "GITHUB_TOKEN",
        "ZENCODE_GITLAB_TOKEN", "GITLAB_TOKEN",
        "ZENCODE_JIRA_API_TOKEN"
    ]

    static func environmentSecrets(in environment: [String: String]) -> Set<String> {
        Set(environmentKeys.compactMap { environment[$0] })
    }

    /// How many values that are no longer in use are still replaced, the latest
    /// ones: a file or a running command may still have them.
    static let maximumReplacedSecrets = 256

    private struct State {
        var current: Set<String> = []
        /// The ones a renewal replaced, the oldest first.
        var replaced: [String] = []
        var matcher: ToolOutputSecretMatcher
    }

    private let constantSecrets: Set<String>
    private let source: Source
    private let state: Mutex<State>

    /// `constantSecrets` never change, and are replaced also when `source` cannot
    /// be read.
    init(constantSecrets: Set<String> = [], source: @escaping Source) {
        self.constantSecrets = constantSecrets
        self.source = source
        state = Mutex(State(matcher: ToolOutputSecretMatcher(secrets: constantSecrets)))
    }

    /// The search for the secrets in use now and for the ones known before.
    ///
    /// It reads the source every time, since a token can be renewed at any moment,
    /// also by another process, and only a change prepares a new search. Call it
    /// once for each result, not for each piece of it.
    @discardableResult
    func refreshed() -> ToolOutputSecretMatcher {
        let values = source().map(Set.init)
        return state.withLock { state in
            guard let values, values != state.current else { return state.matcher }
            state.replaced = (state.replaced + state.current.subtracting(values))
                .filter { !values.contains($0) }
                .suffix(Self.maximumReplacedSecrets)
            state.current = values
            state.matcher = ToolOutputSecretMatcher(
                secrets: values.union(state.replaced).union(constantSecrets)
            )
            return state.matcher
        }
    }
}

extension AgentSettingsManifest {
    /// Every value of the settings that gives access to something. A field that
    /// holds a new kind of secret must be added here.
    var toolOutputSecrets: [String] {
        Array(remoteAPIKeysByProviderID.values)
            + chatGPTSubscriptionAccounts.flatMap { [$0.credentials.accessToken, $0.credentials.refreshToken] }
            + anthropicSubscriptionAccounts.flatMap { [$0.credentials.accessToken, $0.credentials.refreshToken] }
            + [telegram?.botToken].compactMap(\.self)
            + providers.compactMap { URLComponents(string: $0.baseURL)?.password }
    }
}
