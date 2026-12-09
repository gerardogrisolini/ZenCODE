//
//  ZenDoctorDiagnosticsTests.swift
//  ZenCODE
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

/// A file manager that counts the existence checks of each path: every read of
/// a manifest starts with one, so it tells how many times a manifest is read.
private final class ExistenceCountingFileManager: FileManager, @unchecked Sendable {
    private let counts = Mutex<[String: Int]>([:])

    func existenceChecks(of url: URL) -> Int {
        counts.withLock { $0[url.path] ?? 0 }
    }

    override func fileExists(atPath path: String) -> Bool {
        counts.withLock { $0[path, default: 0] += 1 }
        return super.fileExists(atPath: path)
    }
}

/// The diagnostics section of the doctor report. Every test runs the report on
/// a UUID-named support directory with an injected environment and toolchain:
/// never the real `~/.zencode`, the process environment or the process-wide logger.
@Suite("Doctor diagnostics")
struct ZenDoctorDiagnosticsTests {
    private static let setupPath = "zen --setup › Diagnostic logging"
    private static let disabled = "Disabled (default)."

    private static func report(
        in support: URL,
        environment: [String: String] = [:],
        fileManager: FileManager = .default
    ) -> ZenDoctorReport {
        ZenDoctor.runReport(
            fileManager: fileManager,
            environment: environment,
            supportDirectory: support,
            cronToolchain: ZenCronToolchain(crontabPath: nil, sendmailPath: nil)
        )
    }

    private static func diagnostics(in support: URL, environment: [String: String] = [:]) throws -> ZenDoctorSection {
        try #require(report(in: support, environment: environment).sections.first { $0.title == "Diagnostics" })
    }

    private static func loggingCheck(in section: ZenDoctorSection) throws -> ZenDoctorCheck {
        try #require(section.checks.first { $0.id == "diagnostics.logging" })
    }

    @Test(arguments: [nil, .debug, .info, .warning, .error] as [ZenLogLevel?])
    func loggingFollowsTheSavedLevel(level: ZenLogLevel?) throws {
        let support = try SetupSettingsFixture.makeSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        try SetupSettingsFixture.write(SetupSettingsFixture.manifest(diagnosticLogLevel: level), in: support)

        let section = try Self.diagnostics(in: support)
        let check = try Self.loggingCheck(in: section)

        #expect(section.checks.map(\.id) == ["diagnostics.logging"])
        #expect(check.status == .info)
        if let level {
            #expect(check.detail.hasPrefix("Enabled at level \(level.label);"))
            #expect(check.detail.contains("system log") && check.detail.contains(SystemLogEmitter.subsystem))
            #expect(check.remedy?.contains(Self.setupPath) == true)
        } else {
            #expect(check.detail.hasPrefix(Self.disabled))
            #expect(check.remedy == "Enable it with \(Self.setupPath).")
        }
    }

    @Test(arguments: [
        (["ZENCODE_LOG": "debug"], nil, ["ZENCODE_LOG"]),
        (["ZENCODE_LOG_FILE": "/tmp/zen.log"], nil, ["ZENCODE_LOG_FILE"]),
        (["ZENCODE_LOG": "stderr", "ZENCODE_LOG_FILE": "0"], ZenLogLevel.error, ["ZENCODE_LOG", "ZENCODE_LOG_FILE"]),
        (["HOME": "/tmp"], nil, []),
        (["ZENCODE_LOG": "  ", "ZENCODE_LOG_FILE": ""], nil, [])
    ] as [([String: String], ZenLogLevel?, [String])])
    func theFormerVariablesAreReportedAsIgnoredInOneWarningAndNeverChangeTheLevel(
        environment: [String: String],
        savedLevel: ZenLogLevel?,
        reported: [String]
    ) throws {
        let support = try SetupSettingsFixture.makeSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        try SetupSettingsFixture.write(SetupSettingsFixture.manifest(diagnosticLogLevel: savedLevel), in: support)

        let section = try Self.diagnostics(in: support, environment: environment)
        let warnings = section.checks.filter { $0.id == "diagnostics.loggingEnvironmentIgnored" }
        let logging = try Self.loggingCheck(in: section).detail

        #expect(section.checks.count == 1 + warnings.count)
        #expect(logging.hasPrefix(savedLevel.map { "Enabled at level \($0.label);" } ?? Self.disabled))
        #expect(warnings.count == (reported.isEmpty ? 0 : 1))
        for warning in warnings {
            #expect(warning.status == .warning)
            #expect(warning.detail.contains("ignored"))
            #expect(warning.remedy?.contains(Self.setupPath) == true)
            for name in reported {
                #expect(warning.detail.contains(name) && warning.remedy?.contains(name) == true)
            }
        }
    }

    @Test
    func theReportReadsTheSettingsOnceAndReadOnlyWhateverTheirState() throws {
        let support = try SetupSettingsFixture.makeSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let settings = SetupSettingsFixture.settingsURL(in: support)
        let fileManager = ExistenceCountingFileManager()
        let states: [(name: String, expected: String, prepare: () throws -> Void)] = [
            ("missing", Self.disabled, {}),
            ("readable", "Enabled at level INFO;", {
                try SetupSettingsFixture.write(SetupSettingsFixture.manifest(diagnosticLogLevel: .info), in: support)
                // Group-readable on purpose: loading through the store would harden it.
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: settings.path)
            }),
            ("unreadable", Self.disabled, { try Data("{ not json".utf8).write(to: settings) })
        ]

        for (name, expected, prepare) in states {
            try prepare()
            let before = fileManager.existenceChecks(of: settings)

            let sections = Self.report(in: support, fileManager: fileManager).sections

            let diagnostics = try #require(sections.first { $0.title == "Diagnostics" }, "settings \(name)")
            #expect(fileManager.existenceChecks(of: settings) - before == 1, "settings \(name)")
            #expect(try Self.loggingCheck(in: diagnostics).detail.hasPrefix(expected), "settings \(name)")
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: settings.path)
        let absent = support.appendingPathComponent("absent", isDirectory: true)
        let withoutDirectory = try Self.loggingCheck(in: Self.diagnostics(in: absent))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o644)
        #expect(withoutDirectory.detail.hasPrefix(Self.disabled))
        #expect(FileManager.default.fileExists(atPath: absent.path) == false)
    }
}
