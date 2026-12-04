//
//  ToolCallPresentationCompactTargetTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The compact target of a tool call, and the title that appends it to the
/// tool's name.
@Suite("ToolCallPresentation compact target")
struct ToolCallPresentationCompactTargetTests {
    private static let descriptors = Dictionary(
        DirectToolCatalog.baseDescriptors.map { ($0.name, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    private static func call(
        _ name: String,
        _ arguments: [String: Any],
        known: Bool
    ) -> DirectAgentToolCall {
        let call = DirectAgentToolCall(id: "call_1", name: name, argumentsObject: arguments, argumentsJSON: "")
        return known ? call.presented(withKnown: descriptors) : call
    }

    @Test
    func aCallWithAPresentationGivesItsToolOwnedTarget() {
        let read = Self.call("local.read", ["path": "Docs/security.md"], known: true)
        let multiRead = Self.call("local.multiRead", ["paths": ["a.swift", "b.swift"]], known: true)

        #expect(read.presentation != nil)
        #expect(ToolCallPresentation.compactTarget(for: read) == "Docs/security.md")
        #expect(ToolCallPresentation.toolTitle(for: read) == "local.read Docs/security.md")
        // The target the descriptor's presentation finds, where no scalar
        // argument is the target.
        let target = ToolCallPresentation.compactTarget(for: multiRead)
        #expect(target?.isEmpty == false)
        #expect(ToolCallPresentation.toolTitle(for: multiRead) == "local.multiRead \(target ?? "")")
    }

    @Test
    func aCallWithoutAPresentationGivesASafeScalarArgument() {
        let calls: [(DirectAgentToolCall, String?)] = [
            (Self.call("custom.read", ["path": "Sources/main.swift"], known: false), "Sources/main.swift"),
            (Self.call("custom.run", ["command": "swift build", "timeout": 5], known: false), "swift build"),
            // A payload-like argument is not a target, and neither is a path array.
            (Self.call("custom.write", ["content": "secret text"], known: false), nil),
            (Self.call("local.multiRead", ["paths": ["a.swift"]], known: false), nil),
            (Self.call("custom.noop", [:], known: false), nil)
        ]

        for (call, target) in calls {
            #expect(call.presentation == nil)
            #expect(ToolCallPresentation.compactTarget(for: call) == target)
        }
    }

    @Test
    func theTitleIsTheNameFollowedByTheCompactTargetWhenThereIsOne() {
        let calls = [
            Self.call("local.read", ["path": "Docs/security.md"], known: true),
            Self.call("local.read", ["path": "Docs/security.md"], known: false),
            Self.call("local.multiRead", ["paths": ["a.swift", "b.swift"]], known: true),
            Self.call("local.pwd", [:], known: true),
            Self.call("custom.run", ["command": "swift build"], known: false),
            Self.call("custom.write", ["content": "secret text"], known: false),
            Self.call("custom.noop", [:], known: false)
        ]

        for call in calls {
            let expected = ToolCallPresentation.compactTarget(for: call).map { "\(call.name) \($0)" } ?? call.name
            #expect(ToolCallPresentation.toolTitle(for: call) == expected)
        }
        // The tool's name alone for a call without a target.
        #expect(ToolCallPresentation.toolTitle(for: Self.call("custom.noop", [:], known: false)) == "custom.noop")
        #expect(ToolCallPresentation.toolTitle(for: Self.call("custom.run", ["command": "swift build"], known: false))
            == "custom.run swift build")
    }
}
