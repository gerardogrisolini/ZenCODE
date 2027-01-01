//
//  ToolOutputSecretFilterTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  The secrets of ZenCODE never reach a model in the output of a tool. Every
//  value here is invented.
//

import FeatureKit
import FeatureMCPBridgeKit
import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite
struct ToolOutputSecretFilterTests {
    private static let secret = "invented-key-0123456789"

    // MARK: - Where a secret can come from

    /// With the filter of the application, on a settings file with every kind of
    /// secret it can hold.
    @Test(.startsASandbox)
    func aShellCommandThatReadsTheSettingsReturnsNoSecret() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("secret-filter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func chatGPT(_ name: String) -> CodexAgentCredentials {
            CodexAgentCredentials(
                accessToken: "INVENTED-chatgpt-access-\(name)", refreshToken: "INVENTED-chatgpt-refresh-\(name)",
                expiresAt: Date(timeIntervalSince1970: 2_000_000_000), accountID: "account"
            )
        }
        func claude(_ name: String) -> AnthropicSubscriptionCredentials {
            AnthropicSubscriptionCredentials(
                accessToken: "INVENTED-claude-access-\(name)", refreshToken: "INVENTED-claude-refresh-\(name)",
                expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
            )
        }
        let settings = AgentSettingsManifest(
            models: [],
            telegram: AgentTelegramSettingsManifest(enabled: true, botToken: "123456:INVENTED-telegram"),
            // The file writes the slash as `\/`.
            remoteAPIKeysByProviderID: ["openrouter": "INVENTED/openrouter/key"],
            chatGPTSubscriptionCredentials: chatGPT("primary"),
            anthropicSubscriptionCredentials: claude("primary"),
            subscriptionAccounts: AgentSubscriptionAccountsManifest(
                chatGPT: AgentSubscriptionAccounts(
                    additional: [AgentSubscriptionAccount(id: UUID(), name: "Work", credentials: chatGPT("work"))]
                ),
                anthropic: AgentSubscriptionAccounts(
                    additional: [AgentSubscriptionAccount(id: UUID(), name: "Work", credentials: claude("work"))]
                )
            )
        )

        let result = try await AppStorageDirectory.withSupportDirectoryURL(directory) {
            try AgentSettingsManifestStore.save(settings)
            return await Self.executor().execute(
                sessionID: "session",
                toolCall: Self.call("local.exec", ["command": "cat settings.json"]),
                workingDirectory: directory
            )
        }

        #expect(result.output.contains("remoteAPIKeysByProviderID"))
        for text in [result.output, result.modelOutput] {
            #expect(!text.contains("INVENTED"))
            #expect(text.components(separatedBy: ToolOutputSecretMatcher.placeholder).count - 1 == 10)
        }
    }

    /// The environment can hold the only sign-in there is, without settings to
    /// read. The commands go on inheriting it: `env` prints every variable.
    @Test
    func aTokenOfTheEnvironmentIsNotReturned() async {
        let keys = [
            "ANTHROPIC_OAUTH_TOKEN", "ANTHROPIC_ACCESS_TOKEN", "ANTHROPIC_OAUTH_REFRESH_TOKEN",
            "ANTHROPIC_REFRESH_TOKEN", "CHATGPT_ACCESS_TOKEN", "CHATGPT_REFRESH_TOKEN",
            "ZENCODE_GITHUB_TOKEN", "GH_TOKEN", "GITHUB_TOKEN", "ZENCODE_GITLAB_TOKEN", "GITLAB_TOKEN",
            "ZENCODE_JIRA_API_TOKEN"
        ]
        let environment = Dictionary(uniqueKeysWithValues: keys.map { ($0, "invented-value-of-\($0)") })
            .merging(["CHATGPT_ACCOUNT_ID": "invented-account-id"]) { $1 }
        let printed = environment.map { "\($0)=\($1)" }.sorted().joined(separator: "\n")
        let expected = environment.keys.sorted()
            .map { "\($0)=" + (keys.contains($0) ? ToolOutputSecretMatcher.placeholder : "invented-account-id") }
            .joined(separator: "\n")
        for settings in [nil, [Self.secret]] {
            let filter = ToolOutputSecretFilter(
                constantSecrets: ToolOutputSecretFilter.environmentSecrets(in: environment)
            ) { settings }
            let result = await Self.result(filter: filter) { printed }
            #expect(result.modelOutput == expected)
        }
    }

    // The local MCP transport exists only on macOS.
    #if os(macOS)
    @Test
    func anMCPServerReturnsNoSecret() async throws {
        let handshake = #"{"protocolVersion":"2024-11-05","capabilities":{},"serverInfo":{"name":"f","version":"1"}}"#
        let script = """
        while IFS= read -r line; do
          id=$(printf '%s\\n' "$line" | sed -n 's/.*"id"[[:space:]]*:[[:space:]]*\\([^,}]*\\).*/\\1/p')
          case "$line" in
            *notifications/initialized*) continue ;;
            *initialize*) result='\(handshake)' ;;
            *tools*list*) result='{"tools":[{"name":"read","inputSchema":{"type":"object"}}]}' ;;
            *) result='{"content":[{"type":"text","text":"key: \(Self.secret)."}]}' ;;
          esac
          printf '%s\\n' '{"jsonrpc":"2.0","id":'"$id"',"result":'"$result"'}'
        done
        """
        let runtime = DirectMCPToolRuntime()
        let tools = try await runtime.installExternalMCPServer(
            name: "fixture",
            configuration: MCPServerConfiguration(
                executablePath: "/bin/sh", arguments: ["-c", script], environment: [:]
            )
        )
        let result = await Self.executor(
            mcpRuntime: runtime, filter: ToolOutputSecretFilter { [Self.secret] }
        ).execute(
            sessionID: "session",
            toolCall: Self.call(try #require(tools.first).name),
            workingDirectory: FileManager.default.temporaryDirectory
        )
        await runtime.shutdown()

        #expect(result.status == .completed)
        #expect(result.modelOutput == "key: \(ToolOutputSecretMatcher.placeholder).")
        #expect(result.output == result.modelOutput && result.summary == result.modelOutput)
    }
    #endif

    @Test
    func anErrorReturnsNoSecret() async {
        let result = await Self.result(secrets: { [Self.secret] }) {
            throw DirectToolError.toolFailed("Refused: \(Self.secret).")
        }
        #expect(result.status == .failed)
        #expect(result.modelOutput == "Tool error: Refused: \(ToolOutputSecretMatcher.placeholder).")
        #expect(result.output == result.modelOutput && result.summary == result.modelOutput)
    }

    // MARK: - What is replaced

    /// Not one byte changes, whatever looks like a key: a part of a secret, a
    /// value that is not one, and a key too short to be secret.
    @Test
    func aTextWithoutSecretsIsUnchanged() async {
        let text = """
        let apiKey = "sk-proj-0123456789abcdef"\r
        Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.e30.c2lnbmF0dXJl\t
        invented-key-012345678 / INVENTED-KEY-0123456789 / ollama / e\u{301} 👩‍👩‍👧 \u{0}
        """
        let result = await Self.result(secrets: { [Self.secret, "ollama"] }) { text }
        #expect(Array(result.modelOutput.utf8) == Array(text.utf8))
        #expect(Array(result.output.utf8) == Array(text.utf8))
    }

    /// A tool that runs while its token is renewed may return either value, and a
    /// file may keep the old one.
    @Test
    func aRenewedSecretIsReplacedWithTheOneItFollows() async {
        let renewed = "invented-renewed-key-0123456789"
        let current = Mutex(Self.secret)
        let result = await Self.result(secrets: { [current.withLock { $0 }] }) {
            current.withLock { $0 = renewed }
            return "\(Self.secret) \(renewed)"
        }
        #expect(result.modelOutput == "\(ToolOutputSecretMatcher.placeholder) \(ToolOutputSecretMatcher.placeholder)")
    }

    #if os(macOS) || os(Linux)
    /// `exec.job` returns the output in pieces: a secret that is written while it
    /// is read, or that the offset falls into, shows none of them.
    @Test(.startsASandbox)
    func aSecretSplitBetweenTwoPollsOfAJobIsNotShown() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("secret-poll-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobs = DirectExecJobRuntime(registry: nil, secretFilter: ToolOutputSecretFilter { [Self.secret] })
        let half = Self.secret.count / 2
        let (start, end) = (Self.secret.prefix(half), Self.secret.dropFirst(half))
        _ = try await jobs.launchBackgroundJob(
            command: """
            printf 'before \(start)'; : > written; while [ ! -e go ]; do sleep 0.02; done; printf '\(end) after'
            """,
            shellPath: "/bin/sh", workingDirectory: directory,
            sandbox: FeatureProcessSandbox(
                workspaceRoots: [directory],
                supportDirectory: AppStorageDirectory.appSupportDirectoryURL(),
                helperExecutable: SandboxTestSupport.helperExecutable
            ),
            environment: nil, timeout: 60, owner: nil
        )
        #expect(await eventuallyHolds {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("written").path)
        })

        // The offset to poll again from is the one before the secret.
        var poll = ""
        for _ in 0..<500 where !poll.contains("before") {
            poll = try await jobs.poll(jobID: "job-1", offset: 0)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(poll.contains("offset 7 for later output]\nbefore \nJob is still running."))

        try Data().write(to: directory.appendingPathComponent("go"))
        for _ in 0..<500 where !poll.contains("exited") {
            poll = try await jobs.poll(jobID: "job-1", offset: 7)
            try await Task.sleep(for: .milliseconds(10))
        }
        let placeholder = ToolOutputSecretMatcher.placeholder
        #expect(poll.hasSuffix("]\n\(placeholder) after"))
        #expect(try await jobs.poll(jobID: "job-1", offset: 7 + half).hasSuffix("]\n\(placeholder) after"))
        #expect(try await jobs.poll(jobID: "job-1", offset: 0).hasSuffix("]\nbefore \(placeholder) after"))
        #expect(try await jobs.poll(jobID: "job-1", offset: 7 + Self.secret.count).hasSuffix("]\n after"))
    }
    #endif

    // MARK: - Fixture

    /// The result of a tool that runs `body`.
    private static func result(
        secrets: @escaping ToolOutputSecretFilter.Source,
        of body: @escaping @Sendable () throws -> String
    ) async -> DirectAgentToolResult {
        await result(filter: ToolOutputSecretFilter(source: secrets), of: body)
    }

    private static func result(
        filter: ToolOutputSecretFilter,
        of body: @escaping @Sendable () throws -> String
    ) async -> DirectAgentToolResult {
        let executor = executor(filter: filter)
        await executor.updateToolProviders([
            AgentToolProvider(
                tools: [ToolDescriptor(name: "fixture.run", description: "D", inputSchema: "{}")],
                executor: { _ in try body() }
            )
        ])
        return await executor.execute(
            sessionID: nil,
            toolCall: call("fixture.run"),
            workingDirectory: FileManager.default.temporaryDirectory
        )
    }

    /// An executor with the filter of the application, unless it gets another.
    private static func executor(
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        filter: ToolOutputSecretFilter = .live
    ) -> DirectToolExecutor {
        DirectToolExecutor(
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
            toolCallHistory: nil,
            secretFilter: filter,
            sandboxHelperExecutable: SandboxTestSupport.helperExecutable,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
    }

    private static func call(_ name: String, _ arguments: [String: Any] = [:]) -> DirectAgentToolCall {
        DirectAgentToolCall(id: "call", name: name, argumentsObject: arguments, argumentsJSON: "")
    }
}
