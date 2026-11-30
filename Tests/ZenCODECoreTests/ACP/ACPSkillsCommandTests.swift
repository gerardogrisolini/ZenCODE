//
//  ACPSkillsCommandTests.swift
//  ZenCODE
//
//  `/skills` on the ACP wire: the command a client with no skill menu lists,
//  selects with, and the selection the following prompts run with.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
import ZenCODERuntime

/// The notifications an ACP client receives, decoded.
private final class ACPSkillsWire: Sendable {
    private let storage = Mutex<[JSONValue]>([])

    var sink: ACPWriter.Sink {
        { [self] data in
            if let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
                storage.withLock { $0.append(value) }
            }
        }
    }

    private var messages: [[String: JSONValue]] {
        storage.withLock { $0.compactMap(\.objectValue) }
    }

    /// The text of every `agent_message_chunk`, in delivery order.
    var agentTexts: [String] {
        updates(named: "agent_message_chunk").compactMap {
            $0["content"]?.objectValue?["text"]?.acpStringValue
        }
    }

    /// The names the client holds for the session's commands, from the last
    /// `available_commands_update` it received.
    var availableCommandNames: [String] {
        guard let update = updates(named: "available_commands_update").last,
              let commands = update["availableCommands"]?.arrayValue else {
            return []
        }
        return commands.compactMap { $0.objectValue?["name"]?.acpStringValue }
    }

    /// The `session/update` payloads whose kind is `name`, in delivery order.
    func updates(named name: String) -> [[String: JSONValue]] {
        messages.compactMap { message in
            guard message["method"]?.acpStringValue == "session/update",
                  let update = message["params"]?.objectValue?["update"]?.objectValue,
                  update["sessionUpdate"]?.acpStringValue == name else {
                return nil
            }
            return update
        }
    }

    func stopReason(for id: Int) -> String? {
        messages.first { $0["id"] == .number(Double(id)) }?["result"]?
            .objectValue?["stopReason"]?.acpStringValue
    }

    func hasError(for id: Int) -> Bool {
        messages.first { $0["id"] == .number(Double(id)) }?["error"] != nil
    }
}

/// A backend that answers every prompt and keeps the tool providers of the last
/// turn, so the selection the runner hands it can be read back through
/// `skills.list`, the way the model reads it.
private actor SkillsProbeBackend: AgentRuntimeBackend {
    private var prompts: [String] = []
    private var skillProviders: [AgentToolProvider] = []

    func recordedPrompts() -> [String] {
        prompts
    }

    func updateToolProviders(_ providers: [AgentToolProvider], sessionID _: String?) async {
        skillProviders = providers.filter { provider in
            provider.tools.contains { $0.name == PromptSkillToolProvider.listToolName }
        }
    }

    /// The `skills.list` payload of the last turn, or `nil` when the turn was
    /// handed no skill provider.
    func skillListPayload() async throws -> String? {
        guard let provider = skillProviders.last else {
            return nil
        }
        return try await provider.executor(
            AgentToolCall(
                id: "list-skills",
                name: PromptSkillToolProvider.listToolName,
                argumentsJSON: "{}"
            )
        )
    }

    func createSession(
        id _: String,
        cwd _: String,
        systemPrompt _: String?,
        history _: [AgentRuntimeMessage],
        cacheKey _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func createSessionIfNeeded(
        id: String,
        cwd: String,
        systemPrompt: String?,
        history: [AgentRuntimeMessage],
        cacheKey: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        createSession(
            id: id,
            cwd: cwd,
            systemPrompt: systemPrompt,
            history: history,
            cacheKey: cacheKey,
            allowedToolNames: allowedToolNames,
            thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        )
    }

    func updateSessionOptions(
        id _: String,
        systemPrompt _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func closeSession(id _: String) {}
    func shutdown() async {}

    func preloadModel(
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String {
        "skills-probe-model"
    }

    func activeToolDescriptors() async -> [DirectToolDescriptor] {
        []
    }

    func sendPrompt(
        sessionID _: String,
        prompt: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        prompts.append(prompt)
        let reply = "echo: \(prompt)"
        await onEvent(.content(reply))
        return DirectAgentResponse(
            text: reply,
            stopReason: "end_turn",
            modelID: "skills-probe-model"
        )
    }
}

@Suite(.serialized)
struct ACPSkillsCommandTests {
    /// The session the tests run on: a temporary support directory with the
    /// skills of the fixture, and a temporary workspace beside it.
    fileprivate struct Fixture {
        let bridge: ZenCODEACPBridge
        let backend: SkillsProbeBackend
        let wire: ACPSkillsWire
        let sessionID: String
        let workspace: URL
    }

    /// A bare `/skills` answers the installed catalog, with the selected rows
    /// ticked and the shared usage line, and never reaches the model.
    @Test
    func bareSkillsListsTheInstalledCatalogWithoutReachingTheModel() async throws {
        try await Self.withFixture { fixture in
            await fixture.prompt(31, "/skills")

            #expect(fixture.wire.stopReason(for: 31) == "end_turn")
            #expect(await fixture.backend.recordedPrompts().isEmpty)

            let catalog = try #require(
                fixture.wire.agentTexts.last { $0.contains("Installed prompt skills:") }
            )
            let rows = catalog
                .split(separator: "\n")
                .map(String.init)
                .filter { $0.hasPrefix("  ") }
            #expect(rows.count == 2)
            #expect(rows[0].lowercased().contains("alpha"))
            #expect(rows[0].hasSuffix("[selected]"))
            #expect(rows[1].lowercased().contains("beta"))
            #expect(!rows[1].hasSuffix("[selected]"))
            #expect(catalog.hasPrefix("Selected skills: "))
            #expect(catalog.contains("Usage: /skills ["))
        }
    }

    /// The command is announced, so the client can offer it at all.
    @Test
    func skillsIsAnnouncedWithTheOtherCommands() async throws {
        try await Self.withFixture { fixture in
            await fixture.prompt(32, "/skills")

            #expect(fixture.wire.availableCommandNames.contains("skills"))
        }
    }

    /// A selection by name outlives the answer: the next prompt runs with it
    /// instead of the skills the profile declares.
    @Test
    func selectionByNameIsKeptForTheFollowingPrompts() async throws {
        try await Self.withFixture { fixture in
            await fixture.prompt(33, "/skills beta")
            #expect(fixture.wire.stopReason(for: 33) == "end_turn")
            #expect(fixture.wire.agentTexts.last?.hasPrefix("Selected skills: ") == true)

            await fixture.prompt(34, "hello")
            #expect(await fixture.backend.recordedPrompts() == ["hello"])
            let payload = try await fixture.backend.skillListPayload()
            #expect(payload == #"{"skills":[{"description":"beta skill.","name":"beta"}]}"#)
        }
    }

    /// `/skills none` deselects everything, and the profile does not bring its
    /// own skills back at the next prompt.
    @Test
    func noneDeselectsTheProfileSkillsForTheFollowingPrompts() async throws {
        try await Self.withFixture { fixture in
            await fixture.prompt(35, "/skills none")
            #expect(fixture.wire.agentTexts.last?.contains("none") == true)

            await fixture.prompt(36, "hello")
            let payload = try await fixture.backend.skillListPayload()
            #expect(payload == #"{"skills":[]}"#)
        }
    }

    /// A number names the row the catalog lists.
    @Test
    func theCatalogNumbersSelectTheirRow() async throws {
        try await Self.withFixture { fixture in
            await fixture.prompt(37, "/skills 2")

            await fixture.prompt(38, "hello")
            let payload = try await fixture.backend.skillListPayload()
            #expect(payload == #"{"skills":[{"description":"beta skill.","name":"beta"}]}"#)
        }
    }

    /// An agent mention routes the session to another profile, which brings its
    /// own skills: the selection `/skills` made does not survive it.
    @Test
    func anAgentMentionDropsTheSelection() async throws {
        try await Self.withFixture { fixture in
            await fixture.prompt(39, "/skills none")
            await fixture.prompt(40, "@Developer hello")

            #expect(await fixture.backend.recordedPrompts() == ["hello"])
            let payload = try await fixture.backend.skillListPayload()
            #expect(payload == #"{"skills":[{"description":"alpha skill.","name":"alpha"}]}"#)
        }
    }

    /// A name that matches no installed skill is refused with the usage line,
    /// and changes nothing.
    @Test
    func anUnknownSkillNameIsRefusedAndChangesNothing() async throws {
        try await Self.withFixture { fixture in
            await fixture.prompt(41, "/skills gamma")
            #expect(fixture.wire.agentTexts.last?.hasPrefix("ZenCODE: ") == true)
            #expect(fixture.wire.agentTexts.last?.contains("Usage: /skills [") == true)
            #expect(await fixture.backend.recordedPrompts().isEmpty)

            await fixture.prompt(42, "hello")
            let payload = try await fixture.backend.skillListPayload()
            #expect(payload == #"{"skills":[{"description":"alpha skill.","name":"alpha"}]}"#)
        }
    }

    /// The selection is saved with the session and comes back when the client
    /// reloads it: a conversation reopened in the editor keeps the skills it
    /// ran with.
    @Test
    func theSelectionComesBackWhenTheSessionIsLoaded() async throws {
        try await Self.withFixture { fixture in
            await fixture.prompt(43, "/skills beta")
            await fixture.prompt(44, "hello")

            await fixture.bridge.handleLine("""
            {"jsonrpc":"2.0","id":45,"method":"session/close","params":{"sessionId":"\(fixture.sessionID)"}}
            """)
            await fixture.bridge.handleLine("""
            {"jsonrpc":"2.0","id":46,"method":"session/load","params":{"sessionId":"\(fixture.sessionID)",\
            "cwd":"\(fixture.workspace.path)","mcpServers":[]}}
            """)
            #expect(fixture.wire.hasError(for: 46) == false)

            await fixture.prompt(47, "again")
            let payload = try await fixture.backend.skillListPayload()
            #expect(payload == #"{"skills":[{"description":"beta skill.","name":"beta"}]}"#)
        }
    }

    // MARK: - Fixture

    /// Runs `body` on a session whose support directory holds the two skills
    /// `alpha` (declared by the agent) and `beta`.
    private static func withFixture(
        _ body: (Fixture) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-skills-\(UUID().uuidString)", isDirectory: true)
        let supportDirectory = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["alpha", "beta"] {
            try installSkill(name, in: supportDirectory)
        }

        try await AppStorageDirectory.withSupportDirectoryURL(supportDirectory) {
            let backend = SkillsProbeBackend()
            let wire = ACPSkillsWire()
            let bridge = ZenCODEACPBridge(
                configuration: try configuration(workingDirectory: workspace),
                writer: ACPWriter(sink: wire.sink),
                backendFactory: { _, _ in backend }
            )
            try await bridge.newSession(id: nil, params: ["cwd": workspace.path])
            let sessionID = try #require(
                await bridge.sessionConfigurationsForTesting().first?.sessionID
            )
            try await body(Fixture(
                bridge: bridge,
                backend: backend,
                wire: wire,
                sessionID: sessionID,
                workspace: workspace
            ))
            await bridge.shutdown()
        }
    }

    /// The configuration of a session whose agent, `Developer`, declares the
    /// skill `alpha`; `Reviewer` declares none.
    private static func configuration(workingDirectory: URL) throws -> AgentConfiguration {
        try AgentConfiguration(
            hostedModelID: "test-model",
            agentName: AgentProfileStore.developerAgentName,
            availableAgents: [
                AgentProfile(
                    id: AgentProfileRole.developer.rawValue,
                    name: AgentProfileStore.developerAgentName,
                    role: .developer,
                    tools: ["files", "search"],
                    skills: [AgentProfileSkill(name: "alpha")]
                ),
                AgentProfile(
                    id: AgentProfileRole.reviewer.rawValue,
                    name: AgentProfileStore.reviewerAgentName,
                    readOnly: true,
                    role: .reviewer,
                    tools: ["files", "search"]
                ),
            ],
            availableModels: [
                AgentSettingsModelManifest(
                    id: "test-model",
                    kind: .remoteAPI,
                    modelID: "local/test-model"
                )
            ],
            runMode: .acp,
            workingDirectory: workingDirectory
        )
    }

    /// Writes the skill `name` into the catalog under `supportDirectory`.
    private static func installSkill(_ name: String, in supportDirectory: URL) throws {
        let directory = supportDirectory
            .appendingPathComponent("skills", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let markdown = """
        ---
        name: \(name)
        description: \(name) skill.
        ---

        # \(name)

        Guidance for \(name).
        """
        try markdown.write(
            to: directory.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
    }
}

private extension ACPSkillsCommandTests.Fixture {
    /// Sends `text` as the `id`-th prompt of the session and waits for its
    /// answer.
    func prompt(_ id: Int, _ text: String) async {
        await bridge.handleLine("""
        {"jsonrpc":"2.0","id":\(id),"method":"session/prompt","params":{"sessionId":"\(sessionID)",\
        "prompt":[{"type":"text","text":"\(text)"}]}}
        """)
    }
}
