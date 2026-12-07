import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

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

    // MARK: - coordinator

    private static let coordinatorParsingInvalidMessage =
        "agent.create coordinator must be a boolean"

    /// The message of the `invalidArgument` error that `body` throws, or a
    /// description of whatever else happened (nothing, or another error).
    private static func coordinatorParsingInvalidArgumentMessage(
        _ body: () throws -> Void
    ) -> String {
        do {
            try body()
            return "nothing was thrown"
        } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
            return message
        } catch {
            return "unexpected error: \(error)"
        }
    }

    @Test
    func requestedAgentPayloadDefaultsToNoCoordinatorAndCarriesItThroughApplying() {
        #expect(DirectSubAgentRuntime.RequestedAgentPayload(name: "plain").isCoordinator == false)
        let coordinator = DirectSubAgentRuntime.RequestedAgentPayload(
            name: "delegate",
            profileRole: .developer,
            complexity: 5,
            coordinator: true
        )
        #expect(coordinator.isCoordinator)

        // Every `applying` variant preserves the flag.
        #expect(
            coordinator.applying(modelBinding: nil, modelSelection: nil).isCoordinator
        )
        #expect(
            coordinator.applying(
                profileReference: "Developer",
                modelBinding: nil,
                modelSelection: nil
            ).isCoordinator
        )
        let plain = DirectSubAgentRuntime.RequestedAgentPayload(name: "plain")
        #expect(
            plain.applying(
                profileReference: "Developer",
                modelBinding: nil,
                modelSelection: nil
            ).isCoordinator == false
        )
    }

    @Test
    func agentCreateParserReadsCoordinatorAsABooleanDefaultingToFalse() throws {
        func payload(coordinator: JSONValue?) throws -> DirectSubAgentRuntime.RequestedAgentPayload {
            var fields: [String: JSONValue] = ["profileRole": .string("planner")]
            fields["coordinator"] = coordinator
            return try DirectSubAgentRuntime.requestedAgentPayload(
                from: .object(fields),
                fallbackIndex: 0
            )
        }

        #expect(try payload(coordinator: nil).isCoordinator == false)
        #expect(try payload(coordinator: .bool(true)).isCoordinator)
        #expect(try payload(coordinator: .bool(false)).isCoordinator == false)

        // Same lenient reading as the other boolean arguments (`firstBool`).
        let accepted: [(JSONValue, Bool)] = [
            (.string("true"), true),
            (.string(" TRUE "), true),
            (.string("yes"), true),
            (.string("1"), true),
            (.number(1), true),
            (.string("false"), false),
            (.string("no"), false),
            (.string("0"), false),
            (.number(0), false),
        ]
        for (value, expected) in accepted {
            #expect(
                try payload(coordinator: value).isCoordinator == expected,
                "coordinator \(value) should read as \(expected)"
            )
        }

        // A present value that `firstBool` cannot interpret is rejected, never
        // read as false.
        let rejected: [JSONValue] = [
            .null,
            .array([.bool(true)]),
            .object(["value": .bool(true)]),
            .string("maybe"),
        ]
        for value in rejected {
            let message = Self.coordinatorParsingInvalidArgumentMessage {
                _ = try payload(coordinator: value)
            }
            #expect(
                message == Self.coordinatorParsingInvalidMessage,
                "coordinator \(value): \(message)"
            )
        }
    }

    @Test
    func agentCreateParserReadsCoordinatorFromBatchItemsAndTheSingleRootForm() throws {
        let batch = try DirectSubAgentRuntime.requestedAgentPayloads(
            from: [
                "agents": .array([
                    .object([
                        "name": .string("delegate"),
                        "profileRole": .string("developer"),
                        "complexity": .number(8),
                        "coordinator": .bool(true),
                    ]),
                ]),
            ]
        )
        #expect(batch.count == 1)
        #expect(batch[0].isCoordinator)

        // Only the item that asks for it is the coordinator.
        let mixed = try DirectSubAgentRuntime.requestedAgentPayloads(
            from: [
                "agents": .array([
                    .object(["name": .string("first"), "profile": .string("Developer")]),
                    .object([
                        "name": .string("second"),
                        "profile": .string("Developer"),
                        "coordinator": .bool(true),
                    ]),
                ]),
            ]
        )
        #expect(mixed.map(\.isCoordinator) == [false, true])

        // The single root form (no `agents`) accepts it too.
        let root = try DirectSubAgentRuntime.requestedAgentPayloads(
            from: [
                "profileRole": .string("developer"),
                "complexity": .number(8),
                "coordinator": .bool(true),
            ]
        )
        #expect(root.count == 1)
        #expect(root[0].isCoordinator)
        #expect(root[0].profileRole == .developer)
    }

    @Test
    func agentCreateParserRejectsRootCoordinatorMixedWithABatch() throws {
        for value in [JSONValue.bool(true), .bool(false), .string("true"), .null] {
            let message = Self.coordinatorParsingInvalidArgumentMessage {
                _ = try DirectSubAgentRuntime.requestedAgentPayloads(
                    from: [
                        "coordinator": value,
                        "agents": .array([.object(["profileRole": .string("developer")])]),
                    ]
                )
            }
            #expect(message.contains("root agent fields"), "coordinator \(value): \(message)")
        }

        // The legacy `items` alias of the batch is protected the same way.
        let aliasMessage = Self.coordinatorParsingInvalidArgumentMessage {
            _ = try DirectSubAgentRuntime.requestedAgentPayloads(
                from: [
                    "coordinator": .bool(true),
                    "items": .array([.object(["profileRole": .string("developer")])]),
                ]
            )
        }
        #expect(aliasMessage.contains("root agent fields"), "\(aliasMessage)")
    }

    @Test
    func agentCreateParserComparesCoordinatorAcrossAgentsAndItems() throws {
        func batch(coordinator: JSONValue?) -> JSONValue {
            var item: [String: JSONValue] = [
                "name": .string("delegate"),
                "profileRole": .string("planner"),
            ]
            item["coordinator"] = coordinator
            return .array([.object(item)])
        }

        // Batches that differ only in `coordinator` conflict, in both orders.
        let conflicting: [(agents: JSONValue?, items: JSONValue?)] = [
            (.bool(true), nil),
            (nil, .bool(true)),
            (.bool(true), .bool(false)),
        ]
        for (agents, items) in conflicting {
            let message = Self.coordinatorParsingInvalidArgumentMessage {
                _ = try DirectSubAgentRuntime.requestedAgentPayloads(
                    from: [
                        "agents": batch(coordinator: agents),
                        "items": batch(coordinator: items),
                    ]
                )
            }
            #expect(
                message.contains("batch aliases"),
                "agents \(String(describing: agents)) vs items \(String(describing: items)): \(message)"
            )
        }

        // Equivalent spellings do not: an explicit false equals an absent key,
        // and a string `true` equals a boolean `true`.
        let equalPairs: [(agents: JSONValue?, items: JSONValue?, isCoordinator: Bool)] = [
            (.bool(false), nil, false),
            (nil, .bool(false), false),
            (.bool(true), .string("true"), true),
            (.bool(true), .bool(true), true),
        ]
        for (agents, items, isCoordinator) in equalPairs {
            let payloads = try DirectSubAgentRuntime.requestedAgentPayloads(
                from: [
                    "agents": batch(coordinator: agents),
                    "items": batch(coordinator: items),
                ]
            )
            #expect(payloads.count == 1)
            #expect(payloads[0].isCoordinator == isCoordinator)
        }
    }
}
