//
//  SetupEscapeMenuLoopTests.swift
//  ZenCODECoreTests
//
//  The terminal menus of setup answer Esc, Ctrl-C, `q` and the end of input
//  alike with `nil`. These tests drive the menu loops of setup with a
//  scripted selector, a list of answers followed by `nil` forever, and check
//  that each loop ends on that `nil` instead of presenting a menu again, with
//  the state Esc promises: the Agents menu, the bindings of one agent, Memory
//  embeddings, Provider family, Clean memory and the Linux Voice mode menu.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

/// Answers a menu with each scripted value in turn, then with `nil` forever,
/// like a terminal menu whose input has ended, and records every
/// presentation. Past `limit` presentations it records an issue and answers
/// `bailout`, so a loop that presents its menu again after a cancel fails
/// instead of hanging the test run whenever `bailout` ends that loop.
private final class ScriptedMenu<Value> {
    private var answers: [Value?]
    private let limit: Int
    private let bailout: Value?
    private(set) var titles: [String] = []
    private(set) var preselections: [Value] = []

    init(_ answers: [Value?] = [], limit: Int = 20, bailout: Value? = nil) {
        self.answers = answers
        self.limit = limit
        self.bailout = bailout
    }

    var presentations: Int { titles.count }

    func answer(_ title: String, _ preselection: Value) -> Value? {
        titles.append(title)
        preselections.append(preselection)
        guard presentations <= limit else {
            Issue.record("\(title) presented \(presentations) times: the loop does not end")
            return bailout
        }
        return answers.isEmpty ? nil : answers.removeFirst()
    }
}

@Suite
struct SetupEscapeMenuLoopTests {
    private static func expectCancelled(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ body: () throws -> Void
    ) {
        do {
            try body()
            Issue.record("Esc must throw ZenCODESetupError.cancelled", sourceLocation: sourceLocation)
        } catch ZenCODESetupError.cancelled {
            // Expected: the menu above handles the cancel.
        } catch {
            Issue.record("Unexpected error: \(error)", sourceLocation: sourceLocation)
        }
    }

    private static func expectCancelled(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            Issue.record("Esc must throw ZenCODESetupError.cancelled", sourceLocation: sourceLocation)
        } catch ZenCODESetupError.cancelled {
            // Expected: the menu above handles the cancel.
        } catch {
            Issue.record("Unexpected error: \(error)", sourceLocation: sourceLocation)
        }
    }

    // MARK: - Agents

    private static let developer = AgentProfile(
        id: "developer",
        name: "Developer",
        role: .developer,
        tools: ["shell"]
    )
    private static let reviewer = AgentProfile(
        id: "reviewer",
        name: "Reviewer",
        role: .reviewer,
        tools: ["shell"]
    )
    private static let planner = AgentProfile(
        id: "planner",
        name: "Planner",
        role: .planner,
        tools: ["shell"]
    )

    @Test
    func escOnTheAgentsMenuDiscardsTheAgentsAddedAndDeletedInTheVisit() {
        // Add agent, then Delete configured agents, then Esc.
        let menu = ScriptedMenu<Int>([1, 2], bailout: 0)
        var offeredForDeletion: [[String]] = []
        Self.expectCancelled {
            _ = try ZenCODEAgentProfileSetupRunner.editAgents(
                [Self.developer, Self.reviewer],
                write: { _ in },
                selectChoice: { title, _, selected in menu.answer(title, selected) },
                readAgent: { defaultAgent in
                    #expect(defaultAgent == nil)
                    return Self.planner
                },
                promptDeletion: { agents in
                    offeredForDeletion.append(agents.map(\.id))
                    return [1]
                }
            )
        }
        // The deletion saw the agent added in this visit; Esc then threw
        // instead of returning the edited list.
        #expect(offeredForDeletion == [["developer", "reviewer", "planner"]])
        #expect(menu.presentations == 3)
    }

    // MARK: - Provider family

    @Test
    func escOnProviderFamilyEndsTheLoopWithCancelled() {
        let menu = ScriptedMenu<SetupProviderFamily>(bailout: .openAI)
        Self.expectCancelled {
            _ = try ZenCODESetupRunner.promptProviderKind(
                selectFamily: { title, _, selected in menu.answer(title, selected) },
                promptKind: { _ in
                    Issue.record("Esc on Provider family must not open a family submenu")
                    return .chatGPTSubscription
                }
            )
        }
        #expect(menu.titles == ["Provider family"])
    }
}
