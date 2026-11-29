import Foundation
import FeatureKit
import Testing
@testable import swift_tools_feature

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private func processResult(
    exitCode: Int32,
    stdout: String = "",
    stderr: String = "",
    timedOut: Bool = false
) -> FeatureProcessResult {
    FeatureProcessResult(
        exitCode: exitCode,
        stdoutData: Data(stdout.utf8),
        stderrData: Data(stderr.utf8),
        timedOut: timedOut,
        stdoutWasTruncated: false
    )
}

@Suite("SwiftTools argument validation")
struct SwiftToolsArgumentTests {
    @Test func optionValuesRejectOptionLikeAndBlankValues() throws {
        #expect(try SwiftToolsSupport.optionValue(" release ", named: "configuration") == "release")
        #expect(throws: SwiftToolsFeatureError.self) { try SwiftToolsSupport.optionValue("--help", named: "target") }
        #expect(throws: SwiftToolsFeatureError.self) { try SwiftToolsSupport.optionValue("-x", named: "filter") }
        #expect(throws: SwiftToolsFeatureError.self) { try SwiftToolsSupport.optionValue("   ", named: "product") }
        #expect(throws: SwiftToolsFeatureError.self) { try SwiftToolsSupport.optionValue("a\nb", named: "product") }
    }

    @Test func runArgumentsForwardProgramArgumentsVerbatim() throws {
        let input = try decode(
            SwiftRunTool.Input.self,
            #"{"executable":"tool","configuration":"release","arguments":["--flag"," spaced ",""]}"#
        )
        #expect(try SwiftRunTool.arguments(for: input) == ["run", "-c", "release", "tool", "--flag", " spaced "])

        let product = try decode(SwiftRunTool.Input.self, #"{"product":"tool","args":["a"]}"#)
        #expect(try SwiftRunTool.arguments(for: product) == ["run", "tool", "a"])

        let optionLike = try decode(SwiftRunTool.Input.self, #"{"executable":"--disable-sandbox"}"#)
        #expect(throws: SwiftToolsFeatureError.self) { try SwiftRunTool.arguments(for: optionLike) }
    }

    @Test func packageDirectoryResolvesAliasesAndRejectsFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-tools-tests-\(UUID().uuidString)", isDirectory: true)
        let nested = root.appendingPathComponent("pkg", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = nested.appendingPathComponent("Package.swift")
        try "// swift-tools-version: 6.0\n".write(to: file, atomically: true, encoding: .utf8)
        let context = FeatureContext(workingDirectory: root, environment: [:])

        let viaPath = try SwiftToolsSupport.packageDirectory(path: "pkg", workingDirectory: nil, context: context)
        #expect(viaPath.standardizedFileURL.path == nested.standardizedFileURL.path)
        let viaWorkingDirectory = try SwiftToolsSupport.packageDirectory(
            path: "missing", workingDirectory: nested.path, context: context
        )
        #expect(viaWorkingDirectory.standardizedFileURL.path == nested.standardizedFileURL.path)
        let defaulted = try SwiftToolsSupport.packageDirectory(path: " ", workingDirectory: nil, context: context)
        #expect(defaulted.standardizedFileURL.path == root.standardizedFileURL.path)

        #expect(throws: SwiftToolsFeatureError.self) {
            try SwiftToolsSupport.packageDirectory(path: "does-not-exist", workingDirectory: nil, context: context)
        }
        #expect(throws: SwiftToolsFeatureError.self) {
            try SwiftToolsSupport.packageDirectory(path: file.path, workingDirectory: nil, context: context)
        }
    }

}

@Suite("SwiftTools output parsing")
struct SwiftToolsParsingTests {
    @Test func diagnosticsAreParsedAndDeduplicated() {
        let output = """
        Compiling Foo
        /tmp/error-prone/Sources/Foo/A.swift:10:5: error: cannot find 'x' in scope
        /tmp/error-prone/Sources/Foo/A.swift:10:5: error: cannot find 'x' in scope
        /tmp/p/Sources/Foo/B.swift:3:1: warning: variable 'y' was never used
        error: fatalError
        warning: unknown setting
        The word error: appears in prose but is not a diagnostic
        """
        let diagnostics = SwiftToolsSupport.parseDiagnostics(from: output)
        #expect(diagnostics.map(\.formatted) == [
            "/tmp/error-prone/Sources/Foo/A.swift:10:5: cannot find 'x' in scope",
            "/tmp/p/Sources/Foo/B.swift:3:1: variable 'y' was never used",
            "fatalError",
            "unknown setting",
        ])
        #expect(diagnostics.map(\.severity) == [.error, .warning, .error, .warning])
    }

    @Test func testFailuresExcludeRunSummary() {
        let output = """
        ✘ Test "adds numbers" recorded an issue at MathTests.swift:12:9: Expectation failed: (2 + 2 → 4) == 5
        ✘ Test "adds numbers" failed after 0.001 seconds with 1 issue.
        ✘ Test run with 3 tests in 1 suite failed after 0.010 seconds with 1 issue.
        Test Case '-[FooTests.FooTests testBar]' failed (0.001 seconds).
        /tmp/p/Tests/FooTests.swift:20: error: -[FooTests.FooTests testBar] : XCTAssertEqual failed: ("1") is not equal to ("2")
        """
        let failures = SwiftToolsSupport.parseTestFailures(from: output)
        #expect(failures.count == 4)
        #expect(!failures.contains { $0.contains("Test run with") })
        #expect(SwiftToolsSupport.parseTestSummaries(from: output)
            == ["✘ Test run with 3 tests in 1 suite failed after 0.010 seconds with 1 issue."])
    }

    @Test func multipleRunSummariesAreAggregated() {
        let output = """
        ✔ Test run with 12 tests in 3 suites passed after 0.100 seconds.
        ✘ Test run with 4 tests in 1 suite failed after 0.200 seconds with 1 issue.
        Executed 2 tests, with 0 failures (0 unexpected) in 0.001 (0.002) seconds
        """
        let summaries = SwiftToolsSupport.parseTestSummaries(from: output)
        #expect(summaries.count == 2)
        #expect(SwiftToolsSupport.aggregateTestSummary(summaries) == "16 tests in 4 suites across 2 runs failed")
        #expect(SwiftToolsSupport.aggregateTestSummary(Array(summaries.prefix(1))) == nil)
    }


}

@Suite("SwiftTools rendering")
struct SwiftToolsRenderingTests {

    @Test func testResultDoesNotCountAssertionFailuresAsBuildErrors() {
        let stdout = """
        Test Case '-[FooTests.FooTests testBar]' started.
        /tmp/p/Tests/FooTests.swift:20: error: -[FooTests.FooTests testBar] : XCTAssertEqual failed: ("1") is not equal to ("2")
        Test Case '-[FooTests.FooTests testBar]' failed (0.001 seconds).
        Executed 1 test, with 1 failure (0 unexpected) in 0.001 (0.002) seconds
        """
        let rendered = SwiftToolsSupport.renderTestResult(processResult(exitCode: 1, stdout: stdout), command: "swift test")
        #expect(rendered.hasPrefix("command: swift test\nstatus: failed (exit 1)\nexit_code: 1\ntimed_out: false\nstdout_truncated: false\nstderr_truncated: false\nsummary: Executed 1 test, with 1 failure (0 unexpected) in 0.001 (0.002) seconds"))
        #expect(!rendered.contains("Build errors:"))
        #expect(rendered.contains("\nFailing tests: 2\n"))
        #expect(rendered.contains("\nRaw output:\n"))
    }




}
