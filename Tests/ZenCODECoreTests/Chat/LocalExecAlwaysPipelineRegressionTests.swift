// Regression coverage for persistent [A]lways authorization of a pipeline.
import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct LocalExecAlwaysPipelineRegressionTests {
    @Test("Always persists each executable from the reported pipeline independently")
    func pipelineApprovalIsReusableAfterReload() async throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-exec-always-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }

        try await AppStorageDirectory.withSupportDirectoryURL(support) {
            let pipeline = #"swift test --filter ZenTempThoughtTests 2>&1 | grep -E "SPLIT|WHOLE|CHUNKS|error:|passed|failed" | head -30"#
            let approvalHost = PipelineConsentHost(decision: .allowAlways)
            let first = ChatToolConsentAuthorizer(host: approvalHost)
            #expect(await first.authorizationOutcome(for: request(pipeline)) == .allowedAlways)
            #expect(await approvalHost.requestCount == 1)

            // Read the file itself, then use a fresh authorizer so no decision can
            // be satisfied by the first author's in-memory cache.
            let persisted = try AgentPermissionsManifestStore.loadRequired()
            #expect(Set(persisted.localExecAllowedCommands) == Set(["swift", "grep", "head"]))

            let denyHost = PipelineConsentHost(decision: .denyOnce)
            let reloaded = ChatToolConsentAuthorizer(host: denyHost)
            for command in [
                "swift build -c release",
                "grep -i another-pattern another-file",
                "head -n 7 another-file",
                "head -n 2 file | swift --version | grep Swift",
                "grep foo file && head -n 1 file",
            ] {
                #expect(await reloaded.authorizationOutcome(for: request(command, sessionID: "reloaded-session")) == .allowedAlways, "Expected persisted approval for \(command)")
            }
            #expect(await denyHost.requestCount == 0)

            // A new executable must still require consent, even with approved
            // executables before and after it in a different ordering.
            #expect(await reloaded.authorizationOutcome(for: request("head -n 1 file | sed s/a/b/ | grep b", sessionID: "reloaded-session")) == .denied)
            #expect(await denyHost.requestCount == 1)
        }
    }

    @Test("Always reuses pipeline identities in the session cache without the manifest")
    func pipelineApprovalIsReusableFromSessionCache() async throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-exec-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }

        try await AppStorageDirectory.withSupportDirectoryURL(support) {
            let pipeline = #"swift test --filter ZenTempThoughtTests 2>&1 | grep -E "SPLIT|WHOLE|CHUNKS|error:|passed|failed" | head -30"#
            let host = PipelineConsentHost(decision: .allowAlways)
            let authorizer = ChatToolConsentAuthorizer(host: host)
            #expect(await authorizer.authorizationOutcome(for: request(pipeline)) == .allowedAlways)
            #expect(await host.requestCount == 1)

            // An empty second support directory leaves only this author's
            // session cache, without changing the saved permissions file.
            let emptySupport = support.appendingPathComponent("empty")
            try FileManager.default.createDirectory(at: emptySupport, withIntermediateDirectories: true)
            await AppStorageDirectory.withSupportDirectoryURL(emptySupport) {
                for command in ["swift build", "grep another file", "head -n 2 file"] {
                    #expect(await authorizer.isAlreadyAuthorized(request(command)), "Expected cached approval for \(command)")
                }
                #expect(!(await authorizer.isAlreadyAuthorized(request("head file | sed s/a/b/ | grep b"))))
                #expect(await authorizer.isAlreadyAuthorized(request(pipeline)))
                await authorizer.removeCachedDecisions(sessionID: "pipeline-regression")
                #expect(!(await authorizer.isAlreadyAuthorized(request(pipeline))))
                #expect(await host.requestCount == 1)
            }
        }
    }

    private func request(_ command: String, sessionID: String = "pipeline-regression") -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: sessionID,
            toolCallID: UUID().uuidString,
            toolName: "local.exec",
            title: "Run command",
            kind: "execute",
            command: command,
            workingDirectory: "/tmp"
        )
    }
}

private actor PipelineConsentHost: ChatInteractionHost {
    nonisolated let capabilities: ChatChannelCapabilities = [.toolConsent]
    let decision: ChatConsentDecision
    private(set) var requestCount = 0

    init(decision: ChatConsentDecision) { self.decision = decision }

    func requestToolConsent(_ request: AgentToolAuthorizationRequest) async -> ChatConsentDecision? {
        requestCount += 1
        return decision
    }
}
