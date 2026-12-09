//
//  ZenLoggerTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODERuntime

/// The diagnostic logger is off until a saved level configures it. Every test
/// uses a `ZenLogConfigurationStore` of its own and a recording sink: never the
/// process-wide logger, the system log, or the environment.
@Suite("Diagnostic logger")
struct ZenLoggerTests {
    private static func log(
        _ level: ZenLogLevel,
        to store: ZenLogConfigurationStore,
        message: String = "something happened"
    ) -> (records: [SystemLogRecord], evaluatedMessage: Bool) {
        var records: [SystemLogRecord] = []
        var evaluatedMessage = false
        ZenLogger.log(level, .diagnostics, store: store, emit: { records.append($0) }) {
            evaluatedMessage = true
            return message
        }
        return (records, evaluatedMessage)
    }

    @Test
    func aNewStoreIsOffAtEveryLevelAndNeverEvaluatesTheMessage() {
        let store = ZenLogConfigurationStore()

        #expect(store.resolvedConfiguration() == nil)
        #expect(ZenLoggerConfiguration(settingsLevel: nil) == nil)
        for level in ZenLogLevel.allCases {
            let outcome = Self.log(level, to: store)
            #expect(store.isEnabled(for: level) == false, "level \(level.label)")
            #expect(outcome.records.isEmpty && !outcome.evaluatedMessage, "level \(level.label)")
        }
    }

    @Test(arguments: ZenLogLevel.allCases)
    func aConfiguredLevelPassesItselfAndEverythingAboveAndNilTurnsItOff(configured: ZenLogLevel) {
        let store = ZenLogConfigurationStore()
        store.configure(level: configured)

        let expected = ZenLoggerConfiguration(minimumLevel: configured, destination: .systemLog)
        #expect(store.resolvedConfiguration() == expected)
        #expect(ZenLoggerConfiguration(settingsLevel: configured) == expected)
        #expect(expected.destinationDescription == "system log")
        for level in ZenLogLevel.allCases {
            let outcome = Self.log(level, to: store)
            let passes = level >= configured
            #expect(store.isEnabled(for: level) == passes, "\(level.label) at \(configured.label)")
            #expect(outcome.records.count == (passes ? 1 : 0), "\(level.label) at \(configured.label)")
            #expect(outcome.evaluatedMessage == passes, "\(level.label) at \(configured.label)")
        }

        store.configure(level: nil)

        #expect(store.resolvedConfiguration() == nil)
        #expect(ZenLogLevel.allCases.allSatisfy { Self.log($0, to: store).records.isEmpty })
    }

    @Test(arguments: [
        ("debug", ZenLogLevel.debug), ("info", .info), ("warning", .warning), ("error", .error),
        (" Warn ", .warning), ("TRACE", .debug), ("verbose", .debug), ("err", .error),
        ("stderr", nil), ("2", nil), ("1", nil), ("true", nil), ("off", nil), ("0", nil), ("", nil), ("loud", nil)
    ] as [(String, ZenLogLevel?)])
    func levelNamesAndAliasesAreParsedAndTheFormerEnvironmentValuesNameNoLevel(raw: String, expected: ZenLogLevel?) {
        #expect(ZenLogLevel.parse(raw) == expected)
    }
}
