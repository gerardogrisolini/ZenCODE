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
    // MARK: - Detection and validation

    @Test
    func setupIsDetectedAnywhereAfterTheExecutable() {
        #expect(ZenCODESetupCommand.option == "--setup")
        #expect(ZenCODESetupCommand.shouldRun(arguments: ["zen", "--setup"]))
        #expect(ZenCODESetupCommand.shouldRun(arguments: ["zen", "--tui", "--setup"]))
        #expect(ZenCODESetupCommand.shouldRun(arguments: ["zen", "--model", "x", "--setup"]))
        // The launch of ACP terminal authentication: the base launch, then `--setup`.
        #expect(ZenCODESetupCommand.shouldRun(arguments: ["zen", "--acp", "--setup"]))
        #expect(ZenCODESetupCommand.shouldRun(arguments: ["zen", "--acp", "--model", "x", "--setup"]))
        #expect(!ZenCODESetupCommand.shouldRun(arguments: ["zen"]))
        #expect(!ZenCODESetupCommand.shouldRun(arguments: ["zen", "--tui"]))
        // The executable itself is never an option.
        #expect(!ZenCODESetupCommand.shouldRun(arguments: ["--setup"]))
    }

    @Test
    func setupAloneOrRepeatedIsValid() throws {
        try ZenCODESetupCommand.validateArguments(["zen", "--setup"])
        try ZenCODESetupCommand.validateArguments(["zen", "--setup", "--setup"])
        try ZenCODESetupCommand.validateArguments(["zen", "--setup", "--setup", "--setup"])
    }

    @Test
    func setupCannotBeCombinedWithAnyOtherArgument() {
        let cases: [(arguments: [String], conflicting: String)] = [
            (["zen", "--setup", "--tui"], "--tui"),
            (["zen", "--tui", "--setup"], "--tui"),
            (["zen", "--setup", "--telegram"], "--telegram"),
            (["zen", "--setup", "-p", "hello"], "-p"),
            (["zen", "--setup", "--prompt", "hello"], "--prompt"),
            (["zen", "--setup", "-f", "/tmp/prompt.md"], "-f"),
            (["zen", "--setup", "--jsonl"], "--jsonl"),
            (["zen", "--jsonl", "--setup", "-p", "hi"], "--jsonl"),
            (["zen", "--setup", "--model", "provider:model"], "--model"),
            (["zen", "--model", "provider:model", "--setup"], "--model"),
            (["zen", "--setup", "--agent", "Developer"], "--agent"),
            (["zen", "--setup", "--working-directory", "/tmp"], "--working-directory"),
            (["zen", "--setup", "--skills", "all"], "--skills"),
            (["zen", "--setup", "--max-tool-rounds", "5"], "--max-tool-rounds"),
            (["zen", "--setup", "--max-output-tokens", "100"], "--max-output-tokens"),
            (["zen", "--setup", "--worktree", "feature"], "--worktree"),
            (["zen", "--setup", "--ui"], "--ui"),
            (["zen", "--setup", "--setup", "extra"], "extra"),
            // `--acp` as the value of another option is not the ACP option: the
            // base options stay refused without it.
            (["zen", "--setup", "--agent", "--acp"], "--agent"),
            (["zen", "--agent", "--acp", "--setup"], "--agent"),
            (["zen", "--setup", "-p", "--acp"], "-p"),
        ]
        for (arguments, conflicting) in cases {
            #expect(validationError(arguments) == "Options --setup and \(conflicting) cannot be combined.", "\(arguments)")
        }
        #expect(throws: AgentConfigurationError.self) {
            try ZenCODESetupCommand.validateArguments(["zen", "--setup", "--tui"])
        }
    }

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
    func setupWithACPStillRefusesEveryOtherArgument() {
        let cases: [(arguments: [String], conflicting: String)] = [
            (["zen", "--acp", "--setup", "--tui"], "--tui"),
            (["zen", "--tui", "--acp", "--setup"], "--tui"),
            (["zen", "--acp", "--setup", "--telegram"], "--telegram"),
            (["zen", "--acp", "--setup", "-p", "hello"], "-p"),
            (["zen", "--acp", "--setup", "--prompt", "hello"], "--prompt"),
            (["zen", "--acp", "--setup", "-f", "/tmp/prompt.md"], "-f"),
            (["zen", "--acp", "--setup", "--jsonl"], "--jsonl"),
            (["zen", "--jsonl", "--acp", "--setup"], "--jsonl"),
            (["zen", "--acp", "--setup", "--worktree", "feature"], "--worktree"),
            (["zen", "--acp", "--setup", "--ui"], "--ui"),
            (["zen", "--acp", "--setup", "--help"], "--help"),
            (["zen", "--acp", "--setup", "--version"], "--version"),
            (["zen", "--acp", "--setup", "--doctor"], "--doctor"),
            (["zen", "--acp", "--setup", "--install-features"], "--install-features"),
            (["zen", "--acp", "--setup", "--no-features"], "--no-features"),
            (["zen", "--acp", "--setup", "--zen-package-path", "/tmp"], "--zen-package-path"),
            (["zen", "--acp", "--setup", "--unknown"], "--unknown"),
            (["zen", "--acp", "--setup", "extra"], "extra"),
            // The first refused argument is named, whatever the order.
            (["zen", "--acp", "--model", "provider:model", "--tui", "--setup"], "--tui"),
            (["zen", "--acp", "--setup", "--model", "provider:model", "--tui"], "--tui"),
        ]
        for (arguments, conflicting) in cases {
            #expect(validationError(arguments) == "Options --setup and \(conflicting) cannot be combined.", "\(arguments)")
        }
    }

    @Test
    func setupWithACPKeepsTheValueValidationOfAnACPLaunch() {
        #expect(validationError(["zen", "--acp", "--setup", "--max-tool-rounds", "abc"])
            == "Invalid value for --max-tool-rounds: abc")
        #expect(validationError(["zen", "--acp", "--setup", "--max-tool-rounds", "0"])
            == "Invalid value for --max-tool-rounds: 0")
        #expect(validationError(["zen", "--acp", "--setup", "--max-output-tokens", "0"])
            == "Invalid value for --max-output-tokens: 0")
        #expect(validationError(["zen", "--acp", "--setup", "--max-output-tokens", "many"])
            == "Invalid value for --max-output-tokens: many")
        #expect(validationError(["zen", "--acp", "--setup", "--model"])
            == "Missing value for --model.")
        #expect(validationError(["zen", "--setup", "--acp", "--agent"])
            == "Missing value for --agent.")
    }

    @Test
    func setupWithACPNeedsARealSetupOption() {
        // `--setup` as the value of another option is not a setup request:
        // the launch stays refused, as it was before the ACP form existed.
        #expect(validationError(["zen", "--acp", "--model", "--setup"])
            == "Options --setup and --acp cannot be combined.")
        #expect(validationError(["zen", "--acp", "--agent", "--setup"])
            == "Options --setup and --acp cannot be combined.")
        // A real `--setup` after it makes the launch valid again: the value of
        // `--model` is then `--setup`, as in an ACP launch.
        #expect(validationError(["zen", "--acp", "--model", "--setup", "--setup"]) == nil)
    }

    // MARK: - Setup loop

    @Test
    func aConfiguredSetupEndsConfigured() async throws {
        let runs = Mutex(0)
        let configured = try await ZenCODESetupCommand.run(
            setupRunner: {
                runs.withLock { $0 += 1 }
                return .configured
            },
            isConfigured: { true }
        )
        #expect(configured)
        #expect(runs.withLock { $0 } == 1)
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

    @Test
    func aSetupErrorEndsTheCommand() async {
        let runs = Mutex(0)
        await #expect(throws: ZenCODESetupError.self) {
            _ = try await ZenCODESetupCommand.run(
                setupRunner: {
                    runs.withLock { $0 += 1 }
                    throw ZenCODESetupError.nonInteractiveTerminal
                },
                isConfigured: { true }
            )
        }
        #expect(runs.withLock { $0 } == 1)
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
    // MARK: - Message

    @Test
    func theNotConfiguredMessagePointsToSetup() {
        #expect(ZenCODESetupRequirement.notConfiguredMessage
            == "ZenCODE is not configured. Run `zen --setup` to configure it, then start zen again.")
        #expect(ZenCODESetupRequirement.NotConfiguredError().localizedDescription
            == ZenCODESetupRequirement.notConfiguredMessage)
        #expect(ZenCODESetupRequirement.NotConfiguredError().errorDescription
            == ZenCODESetupRequirement.notConfiguredMessage)
    }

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

    // MARK: - Applicability

    @Test
    func acpIsTheOnlyModeExemptFromTheGate() {
        // Exempt: ACP, selected by `--acp`.
        #expect(!ZenCODESetupRequirement.gateApplies(arguments: ["zen", "--acp"]))
        #expect(!ZenCODESetupRequirement.gateApplies(arguments: ["zen", "--acp", "--acp"]))
        #expect(!ZenCODESetupRequirement.gateApplies(
            arguments: ["zen", "--acp", "--model", "provider:model"]
        ))
        #expect(!ZenCODESetupRequirement.gateApplies(
            arguments: ["zen", "--agent", "Developer", "--acp"]
        ))

        // Gated: the TUI (default or option), headless, JSONL, and Telegram.
        let gated: [[String]] = [
            ["zen"],
            ["zen", "--tui"],
            ["zen", "-p", "hello"],
            ["zen", "--prompt", "hello"],
            ["zen", "-f", "/tmp/prompt.md"],
            ["zen", "--jsonl", "-p", "hello"],
            ["zen", "--telegram"],
            ["zen", "--model", "provider:model"],
            ["zen", "--agent", "Developer"],
        ]
        for arguments in gated {
            #expect(ZenCODESetupRequirement.gateApplies(arguments: arguments), "\(arguments)")
        }
    }

    @Test
    func anOptionValueIsNeverReadAsTheACPOption() {
        // The value of `--agent` (or of any other option that takes one) is
        // not `--acp`, whatever follows it.
        #expect(ZenCODESetupRequirement.gateApplies(arguments: ["zen", "--agent", "--acp"]))
        #expect(ZenCODESetupRequirement.gateApplies(
            arguments: ["zen", "--skills", "--acp", "--tui"]
        ))
        #expect(ZenCODESetupRequirement.gateApplies(
            arguments: ["zen", "--working-directory", "--acp"]
        ))
        // A real `--acp` after the value of another option still counts.
        #expect(!ZenCODESetupRequirement.gateApplies(
            arguments: ["zen", "--model", "x", "--acp"]
        ))
    }

    // MARK: - Requirement

    @Test
    func anEmptySupportDirectoryRequiresSetup() throws {
        let supportDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenCODESetupGate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDirectory) }

        AppStorageDirectory.withSupportDirectoryURL(supportDirectory) {
            #expect(ZenCODESetupRequirement.isRequired())
        }
    }
}
