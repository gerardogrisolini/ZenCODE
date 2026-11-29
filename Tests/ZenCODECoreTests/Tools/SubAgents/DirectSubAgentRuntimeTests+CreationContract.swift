import Foundation
import Testing
import ToolCore
@testable import ZenCODECore

extension DirectSubAgentRuntimeTests {

    @Test
    func agentCreateParserSupportsCanonicalRootAndBatchForms() throws {
        let root = try DirectSubAgentRuntime.requestedAgentPayloads(
            from: [
                "name": .string("root-worker"),
                "profile": .string("Developer"),
                "model": .string("balanced"),
            ]
        )
        #expect(root.count == 1)
        #expect(root[0].name == "root-worker")
        #expect(root[0].profileReference == "Developer")

        let batch = try DirectSubAgentRuntime.requestedAgentPayloads(
            from: [
                "agents": .array([
                    .object([
                        "name": .string("first"),
                        "profile": .string("Developer"),
                        "model": .string("balanced"),
                    ]),
                    .object([
                        "name": .string("second"),
                        "profile": .string("Reviewer"),
                        "model": .string("fast"),
                    ]),
                ]),
            ]
        )
        #expect(batch.map(\.name) == ["first", "second"])
        #expect(batch.map(\.profileReference) == ["Developer", "Reviewer"])

        let legacyObjectBatch = try DirectSubAgentRuntime.requestedAgentPayloads(
            from: [
                "items": .object([
                    "title": .string("legacy-batch-worker"),
                    "agent": .string("Developer"),
                    "modelID": .string("balanced"),
                ]),
            ]
        )
        #expect(legacyObjectBatch.count == 1)
        #expect(legacyObjectBatch[0].name == "legacy-batch-worker")
        #expect(legacyObjectBatch[0].profileReference == "Developer")
        #expect(legacyObjectBatch[0].requestedModelID == "balanced")

        let matchingCanonicalAndLegacyBatches = try DirectSubAgentRuntime.requestedAgentPayloads(
            from: [
                "agents": .array([
                    .object([
                        "name": .string("equivalent"),
                        "profile": .string("Developer"),
                        "model": .string("balanced"),
                    ]),
                ]),
                "items": .array([
                    .object([
                        "title": .string("equivalent"),
                        "agent": .string("developer"),
                        "modelID": .string("BALANCED"),
                    ]),
                ]),
            ]
        )
        #expect(matchingCanonicalAndLegacyBatches.count == 1)
        #expect(matchingCanonicalAndLegacyBatches[0].name == "equivalent")

        do {
            _ = try DirectSubAgentRuntime.requestedAgentPayloads(
                from: [
                    "profile": .string("Developer"),
                    "agents": .array([
                        .object(["profile": .string("Reviewer")]),
                    ]),
                ]
            )
            Issue.record("Expected mixed root and batch forms to be rejected.")
        } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
            #expect(message.contains("root agent fields"))
        }
    }

    @Test
    func agentCreateParserRejectsConflictingAliasesAndBatches() throws {
        do {
            _ = try DirectSubAgentRuntime.requestedAgentPayload(
                from: .object([
                    "profile": .string("Developer"),
                    "agent": .string("Reviewer"),
                ]),
                fallbackIndex: 0
            )
            Issue.record("Expected conflicting profile aliases to be rejected.")
        } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
            #expect(message.contains("profile aliases"))
            #expect(message.contains("profile, agent"))
        }

        do {
            _ = try DirectSubAgentRuntime.requestedAgentPayloads(
                from: [
                    "agents": .array([.object(["profile": .string("Developer")])]),
                    "items": .array([.object(["profile": .string("Reviewer")])]),
                ]
            )
            Issue.record("Expected conflicting batch aliases to be rejected.")
        } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
            #expect(message.contains("batch aliases"))
            #expect(message.contains("agents, items"))
        }
    }

    @Test
    func agentCreateParserReadsNewFieldsFromCanonicalAndSnakeCaseKeys() throws {
        let canonical = try DirectSubAgentRuntime.requestedAgentPayload(
            from: .object([
                "profileRole": .string("planner"),
                "complexity": .number(7),
                "workingDirectory": .string("Sources/ZenCODECore"),
            ]),
            fallbackIndex: 0
        )
        #expect(canonical.profileRole == .planner)
        #expect(canonical.complexity == 7)
        #expect(canonical.workingDirectory == "Sources/ZenCODECore")
        // An item without profile still parses: the "exactly one of profile
        // and profileRole" rule and the missing-profile error are runtime concerns.
        #expect(canonical.profileReference == nil)

        let snakeCase = try DirectSubAgentRuntime.requestedAgentPayload(
            from: .object([
                "profile_role": .string("  Reviewer  "),
                "working_directory": .string("  Tests  "),
            ]),
            fallbackIndex: 0
        )
        #expect(snakeCase.profileRole == .reviewer)
        #expect(snakeCase.workingDirectory == "Tests")
        #expect(snakeCase.complexity == nil)

        let matchingAliases = try DirectSubAgentRuntime.requestedAgentPayload(
            from: .object([
                "profileRole": .string("builder"),
                "profile_role": .string("BUILDER"),
                "workingDirectory": .string("Docs"),
                "working_directory": .string("Docs"),
            ]),
            fallbackIndex: 0
        )
        #expect(matchingAliases.profileRole == .builder)
        #expect(matchingAliases.workingDirectory == "Docs")

        // Blank values are ignored so they cannot shadow an informative alias.
        let blankShadow = try DirectSubAgentRuntime.requestedAgentPayload(
            from: .object([
                "profileRole": .string("  "),
                "profile_role": .string("tester"),
                "workingDirectory": .string("\n"),
                "working_directory": .string("Sources"),
                "complexity": .string("  "),
            ]),
            fallbackIndex: 0
        )
        #expect(blankShadow.profileRole == .tester)
        #expect(blankShadow.workingDirectory == "Sources")
        #expect(blankShadow.complexity == nil)

        let absent = try DirectSubAgentRuntime.requestedAgentPayload(
            from: .object(["profile": .string("Developer")]),
            fallbackIndex: 0
        )
        #expect(absent.profileRole == nil)
        #expect(absent.complexity == nil)
        #expect(absent.workingDirectory == nil)

        for role in AgentProfileRole.allCases {
            let payload = try DirectSubAgentRuntime.requestedAgentPayload(
                from: .object(["profileRole": .string(role.rawValue)]),
                fallbackIndex: 0
            )
            #expect(payload.profileRole == role)
        }
    }

    @Test
    func agentCreateParserTreatsNewFieldsAsRootFieldsInBatchesAndComparesThemAcrossAliases() throws {
        let rootFields: [(String, JSONValue)] = [
            ("profileRole", .string("developer")),
            ("profile_role", .string("developer")),
            ("complexity", .number(5)),
            ("workingDirectory", .string("Sources")),
            ("working_directory", .string("Sources")),
        ]
        for (key, value) in rootFields {
            do {
                _ = try DirectSubAgentRuntime.requestedAgentPayloads(
                    from: [
                        key: value,
                        "agents": .array([.object(["profile": .string("Developer")])]),
                    ]
                )
                Issue.record("Expected root \(key) mixed with a batch to be rejected.")
            } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
                #expect(message.contains("root agent fields"))
            }
        }

        // The same fields at the root alone form a single agent.
        let root = try DirectSubAgentRuntime.requestedAgentPayloads(
            from: [
                "profile_role": .string("reviewer"),
                "complexity": .number(4),
                "working_directory": .string("Tests"),
            ]
        )
        #expect(root.count == 1)
        #expect(root[0].profileRole == .reviewer)
        #expect(root[0].complexity == 4)
        #expect(root[0].workingDirectory == "Tests")

        let matching = try DirectSubAgentRuntime.requestedAgentPayloads(
            from: [
                "agents": .array([
                    .object([
                        "profileRole": .string("planner"),
                        "complexity": .number(6),
                        "workingDirectory": .string("Sources"),
                    ]),
                ]),
                "items": .array([
                    .object([
                        "profile_role": .string("Planner"),
                        "complexity": .string("6"),
                        "working_directory": .string("Sources"),
                    ]),
                ]),
            ]
        )
        #expect(matching.count == 1)
        #expect(matching[0].profileRole == .planner)
        #expect(matching[0].complexity == 6)
        #expect(matching[0].workingDirectory == "Sources")

        let variations: [[String: JSONValue]] = [
            ["profile_role": .string("reviewer"), "complexity": .number(6), "working_directory": .string("Sources")],
            ["profile_role": .string("planner"), "complexity": .number(7), "working_directory": .string("Sources")],
            ["profile_role": .string("planner"), "complexity": .number(6), "working_directory": .string("Tests")],
        ]
        for variation in variations {
            do {
                _ = try DirectSubAgentRuntime.requestedAgentPayloads(
                    from: [
                        "agents": .array([
                            .object([
                                "profileRole": .string("planner"),
                                "complexity": .number(6),
                                "workingDirectory": .string("Sources"),
                            ]),
                        ]),
                        "items": .array([.object(variation)]),
                    ]
                )
                Issue.record("Expected batches differing in a new field to be rejected.")
            } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
                #expect(message.contains("batch aliases"))
            }
        }
    }
}
