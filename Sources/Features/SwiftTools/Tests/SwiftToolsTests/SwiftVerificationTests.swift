//
//  SwiftVerificationTests.swift
//  SwiftToolsTests
//
//  What the tools declare to their host, and the evidence a build or a test run
//  states about itself. Process results are synthetic: nothing is compiled.
//

import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import swift_tools_feature

@Suite
struct SwiftVerificationTests {
    @Test("Build and test declare a verification, the reading tools an observation, the rest nothing")
    func hostContracts() {
        let tools = [
            AnyFeatureTool(SwiftBuildTool()), AnyFeatureTool(SwiftTestTool()), AnyFeatureTool(SwiftOutlineTool()),
            AnyFeatureTool(SwiftDefinitionTool()), AnyFeatureTool(SwiftReferencesTool()),
            AnyFeatureTool(SwiftRunTool()), AnyFeatureTool(SwiftPackageTool())
        ]
        #expect(tools.map(\.descriptor.hostContract) == [
            ToolHostContract(effect: .verification), ToolHostContract(effect: .verification),
            ToolHostContract(effect: .observation), ToolHostContract(effect: .observation),
            ToolHostContract(effect: .observation), nil, nil
        ])
    }

    @Test("A passing test run states its command and the structured report")
    func passingTest() throws {
        let report = SwiftToolsSupport.testReport(Self.result(), command: Self.testCommand)
        let evidence = try #require(report.featureInvocationVerification)

        #expect(evidence.invocation == Self.testCommand)
        #expect(evidence.succeeded)
        #expect(evidence.summary == report.text)
        #expect(evidence.summary.hasPrefix("command: \(Self.testCommand)\nstatus: passed (exit 0)\n"))
    }

    @Test("A failing test run states the failure without the raw output")
    func failingTest() throws {
        let report = SwiftToolsSupport.testReport(
            Self.result(exitCode: 1, stdout: "a line of the raw log"), command: Self.testCommand
        )
        let evidence = try #require(report.featureInvocationVerification)

        #expect(!evidence.succeeded)
        #expect(report.text.contains("a line of the raw log"))
        #expect(!evidence.summary.contains("a line of the raw log"))
        #expect(evidence.summary.contains("status: failed (exit 1)"))
        #expect(report.text.hasPrefix(evidence.summary))
    }

    @Test("A test run that timed out or lost output states nothing")
    func inconclusiveTest() {
        for result in [
            Self.result(timedOut: true),
            Self.result(stdoutWasTruncated: true),
            Self.result(stderrWasTruncated: true)
        ] {
            #expect(SwiftToolsSupport.testReport(result, command: Self.testCommand).featureInvocationVerification == nil)
        }
    }

    @Test("A build states only its command and status, even with partial diagnostics")
    func build() throws {
        for (exitCode, status) in [(Int32(0), "success (exit 0)"), (1, "failed (exit 1)")] {
            let report = SwiftToolsSupport.buildReport(
                Self.result(
                    exitCode: exitCode,
                    stderr: "/tmp/File.swift:1:1: error: broken",
                    stderrWasTruncated: true
                ),
                command: "swift build"
            )
            let evidence = try #require(report.featureInvocationVerification)

            #expect(evidence.invocation == "swift build")
            #expect(evidence.succeeded == (exitCode == 0))
            #expect(evidence.summary == "command: swift build\nstatus: \(status)")
            #expect(report.text.contains("broken"))
        }
    }

    @Test("A build that timed out, or a command that spans several lines, states nothing")
    func uninterpretableRuns() {
        #expect(SwiftToolsSupport.buildReport(Self.result(timedOut: true), command: "swift build")
            .featureInvocationVerification == nil)
        #expect(SwiftToolsSupport.testReport(Self.result(), command: "swift test 'a\nb'")
            .featureInvocationVerification == nil)
    }

    @Test("The output the model reads is the report alone, byte for byte")
    func outputEncodesAsTheReportAlone() throws {
        let report = SwiftToolsSupport.testReport(
            Self.result(exitCode: 1, stdout: "path/with/slash \"quoted\""), command: Self.testCommand
        )
        #expect(try JSONEncoder().encode(report) == JSONEncoder().encode(report.text))
        #expect(report.text == SwiftToolsSupport.renderTestResult(
            Self.result(exitCode: 1, stdout: "path/with/slash \"quoted\""), command: Self.testCommand
        ))
    }

    private static let testCommand = "swift test --filter CacheTests"

    private static func result(
        exitCode: Int32 = 0,
        stdout: String = "",
        stderr: String = "",
        timedOut: Bool = false,
        stdoutWasTruncated: Bool = false,
        stderrWasTruncated: Bool = false
    ) -> FeatureProcessResult {
        FeatureProcessResult(
            exitCode: exitCode,
            stdoutData: Data(stdout.utf8),
            stderrData: Data(stderr.utf8),
            timedOut: timedOut,
            stdoutWasTruncated: stdoutWasTruncated,
            stderrWasTruncated: stderrWasTruncated
        )
    }
}
