//
//  ZenCODESetupCommandTests.swift
//  ZenCODETests
//
//  `zen --setup`, the only way into the interactive setup, and the startup
//  gate that stops every other mode except ACP while ZenCODE is not
//  configured.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore

@Suite
struct ZenCODESetupCommandTests {

    // MARK: - ACP terminal authentication launch

    @Test
    func setupWithTheACPBaseLaunchIsValid() throws {
        let valid: [[String]] = [
            // What a standard client runs: its base launch, then the method's `args`.
            ["zen", "--acp", "--setup"],
            ["zen", "--acp", "--agent", "Developer", "--setup"],
            ["zen", "--acp", "--model", "provider:model", "--setup"],
            ["zen", "--acp", "--working-directory", "/tmp", "--setup"],
            ["zen", "--acp", "--skills", "all", "--setup"],
            ["zen", "--acp", "--max-tool-rounds", "5", "--setup"],
            ["zen", "--acp", "--max-output-tokens", "100", "--setup"],
            [
                "zen", "--agent", "Developer", "--model", "provider:model",
                "--working-directory", "/tmp", "--skills", "none",
                "--max-tool-rounds", "5", "--max-output-tokens", "100",
                "--acp", "--setup",
            ],
            // The order and the repetitions are free, as for any launch.
            ["zen", "--setup", "--acp"],
            ["zen", "--setup", "--model", "provider:model", "--acp"],
            ["zen", "--acp", "--acp", "--setup", "--setup"],
            ["zen", "--acp", "--model", "a:b", "--model", "c:d", "--setup"],
            // A value that looks like an option belongs to its option.
            ["zen", "--acp", "--agent", "--tui", "--setup"],
        ]
        for arguments in valid {
            #expect(validationError(arguments) == nil, "\(arguments)")
            #expect(ZenCODESetupCommand.shouldRun(arguments: arguments), "\(arguments)")
        }
    }

    @Test
    func aCancelledSetupReportsWhetherAConfigurationExists() async throws {
        let unconfigured = try await ZenCODESetupCommand.run(
            setupRunner: { .cancelled },
            isConfigured: { false }
        )
        #expect(!unconfigured)

        // A cancel over an existing valid configuration still ends configured.
        let stillConfigured = try await ZenCODESetupCommand.run(
            setupRunner: { .cancelled },
            isConfigured: { true }
        )
        #expect(stillConfigured)

        // The outcome alone never decides: a completed setup is checked too.
        let configuredButInvalid = try await ZenCODESetupCommand.run(
            setupRunner: { .configured },
            isConfigured: { false }
        )
        #expect(!configuredButInvalid)
    }

    @Test
    func aResetOrAReplacedSupportDirectoryOpensTheSetupAgain() async throws {
        let outcomes = Mutex<[SetupOutcome]>([.reset, .dataReplaced, .reset, .configured])
        let runs = Mutex(0)
        let checks = Mutex(0)
        let configured = try await ZenCODESetupCommand.run(
            setupRunner: {
                runs.withLock { $0 += 1 }
                return outcomes.withLock { $0.removeFirst() }
            },
            isConfigured: {
                checks.withLock { $0 += 1 }
                return true
            }
        )
        #expect(configured)
        #expect(runs.withLock { $0 } == 4)
        #expect(outcomes.withLock { $0.isEmpty })
        // Only the final outcome is checked.
        #expect(checks.withLock { $0 } == 1)

        let afterReset = try await ZenCODESetupCommand.run(
            setupRunner: {
                outcomes.withLock { $0.isEmpty ? .cancelled : $0.removeFirst() }
            },
            isConfigured: { false }
        )
        #expect(!afterReset)
    }

    private func validationError(_ arguments: [String]) -> String? {
        do {
            try ZenCODESetupCommand.validateArguments(arguments)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

@Suite
struct ZenCODESetupGateTests {

    @Test
    func theJSONLErrorFrameCarriesTheConfigurationCategoryAndTheMessage() throws {
        let error = ZenCODESetupRequirement.NotConfiguredError()
        #expect(ZenCODEHeadlessJSONLProtocol.publicError(for: error).category.rawValue == "configuration")
        #expect(ZenCODEHeadlessJSONLProtocol.PublicErrorMessages.notConfigured
            == ZenCODESetupRequirement.notConfiguredMessage)

        let data = try #require(ZenCODEHeadlessJSONLProtocol.framedErrorData(error, runID: "run-1"))
        #expect(data.last == UInt8(ascii: "\n"))
        let record = try JSONDecoder().decode(JSONValue.self, from: data)
        let object = try #require(record.objectValue)
        #expect(object.keys.sorted() == ["category", "message", "run_id", "schema_version", "type"])
        #expect(object["type"]?.stringValue == "error")
        #expect(object["run_id"]?.stringValue == "run-1")
        #expect(object["schema_version"]?.intValue == ZenCODEHeadlessJSONLProtocol.schemaVersion)
        #expect(object["category"]?.stringValue == "configuration")
        #expect(object["message"]?.stringValue == ZenCODESetupRequirement.notConfiguredMessage)
    }
}
