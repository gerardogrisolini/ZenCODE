import Foundation
import Testing
import ToolCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GitlabTools

@Suite
struct GitLabTruncationTests {
    @Test
    func clipKeepsHeadOrTailOnScalarBoundaries() {
        #expect(GitLabText.clip("short", maxBytes: 100) == "short")
        let text = String(repeating: "àè", count: 100) // 400 bytes, 2 bytes per scalar
        let head = GitLabText.clip(text, maxBytes: 51)
        #expect(head.hasPrefix(String(repeating: "àè", count: 12) + "à\n[truncated: first 50 of 400 bytes shown]"))
        let tail = GitLabText.clip(text, maxBytes: 51, keep: .tail)
        #expect(tail.hasPrefix("[truncated: last 50 of 400 bytes shown]\n"))
        #expect(tail.hasSuffix("àè"))
        #expect(!head.contains("\u{FFFD}") && !tail.contains("\u{FFFD}"))
        #expect(GitLabText.oneLine("a\n  b \n\nc", max: 100) == "a b c")
        #expect(GitLabText.oneLine(String(repeating: "x", count: 50), max: 10).count == 10)
    }

    @Test
    func everyToolOutputIsCappedByItsCeiling() async throws {
        let huge = String(repeating: "Lorem ipsum dolor sit amet. ", count: 20_000)
        let body = try JSONValue.object(["tag_name": .string("v1"), "description": .string(huge)]).jsonData()
        let transport = FakeTransport([.init(body: String(decoding: body, as: UTF8.self))])
        let output = try await GitLabReleaseGetTool().execute(
            Fixture.args(#"{"tag":"v1","maxBytes":999999}"#), runtime: Fixture.runtime(transport)
        )
        // maxBytes is clamped to 60000 and the tool ceiling is 80000.
        #expect(output.utf8.count < 61_000)
        #expect(output.contains("[truncated: first 60000 of"))
    }

    @Test
    func mergeRequestChangesListFilesAndCutDiffs() async throws {
        let diff = String(repeating: "+added line with some text\\n", count: 400)
        let files = """
        [{"old_path":"a.swift","new_path":"a.swift","diff":"@@ -1 +1 @@\\n\(diff)"},
         {"old_path":"old.swift","new_path":"new.swift","renamed_file":true,"diff":""},
         {"old_path":"gone.swift","new_path":"gone.swift","deleted_file":true,"diff":"@@ -1 +0,0 @@\\n-x"},
         {"old_path":"big.bin","new_path":"big.bin","new_file":true,"too_large":true,"diff":""}]
        """
        let transport = FakeTransport([.init(headers: ["X-Next-Page": "2"], body: files)])
        let output = try await GitLabMRChangesTool().execute(
            Fixture.args(#"{"iid":5,"maxBytes":1200}"#), runtime: Fixture.runtime(transport)
        )
        #expect(transport.requests[0].url?.absoluteString
            == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo/merge_requests/5/diffs?per_page=30&page=1")
        #expect(output.contains("M a.swift"))
        #expect(output.contains("R new.swift ← old.swift"))
        #expect(output.contains("D gone.swift"))
        #expect(output.contains("A big.bin (diff too large, omitted by GitLab)"))
        #expect(output.contains("pass page=2"))
        #expect(output.contains("=== a.swift\n@@ -1 +1 @@"))
        #expect(output.contains("[truncated: first 1200 of"))
        #expect(output.utf8.count < 1_800)

        let listOnly = FakeTransport([.init(body: files)])
        let names = try await GitLabMRChangesTool().execute(
            Fixture.args(#"{"iid":5,"diffs":false}"#), runtime: Fixture.runtime(listOnly)
        )
        #expect(!names.contains("Diffs:"))

        // Older GitLab: /diffs is missing, /changes is used.
        let legacy = FakeTransport([
            .init(status: 404, body: #"{"error":"404 Not Found"}"#),
            .init(body: #"{"changes":[{"old_path":"a.swift","new_path":"a.swift","diff":"@@ -1 +1 @@\n+x"}]}"#)
        ])
        let fallback = try await GitLabMRChangesTool().execute(Fixture.args(#"{"iid":5}"#), runtime: Fixture.runtime(legacy))
        #expect(legacy.requests[1].url?.absoluteString.hasSuffix("/merge_requests/5/changes") == true)
        #expect(fallback.contains("M a.swift"))
    }
}

@Suite
struct GitLabLogDigestTests {
    private static let trace = [
        "\u{1B}[0KRunning with gitlab-runner 17.0.0\u{1B}[0;m",
        "section_start:1733600000:step_script\r\u{1B}[0K\u{1B}[32;1m$ swift test\u{1B}[0;m",
        "2026-12-08T17:03:50.123456Z 00O Compiling Demo",
        "2026-12-08T17:03:51.123456Z 00E error: cannot find 'x' in scope",
        "Test Suite 'All tests' failed",
        "section_end:1733600100:step_script\r\u{1B}[0K",
        "\u{1B}[31;1mERROR: Job failed: exit code 1\u{1B}[0;m"
    ].joined(separator: "\n") + "\n"

    @Test
    func stripsAnsiSectionMarkersAndTimestamps() {
        let lines = GitLabLogDigest.lines(of: Self.trace).map(String.init)
        #expect(lines.first == "Running with gitlab-runner 17.0.0")
        #expect(lines.contains("$ swift test"))
        #expect(lines.contains("Compiling Demo"))
        #expect(lines.contains("error: cannot find 'x' in scope"))
        #expect(lines.last == "ERROR: Job failed: exit code 1")
        #expect(!lines.contains { $0.contains("\u{1B}") || $0.contains("section_start") || $0.contains("section_end") })
    }

    @Test
    func digestShowsErrorsGrepAndTailWithinTheBudget() async throws {
        let digest = GitLabLogDigest.render(log: Self.trace, tail: 2, includeErrors: true, grep: "compiling", maxBytes: 5_000)
        #expect(digest.contains("Error lines (3 found, last 3 shown):"))
        #expect(digest.contains("error: cannot find 'x' in scope"))
        #expect(digest.contains("Lines matching \"compiling\" (1 found"))
        #expect(digest.contains("Last 2 lines:"))
        #expect(digest.hasSuffix("ERROR: Job failed: exit code 1"))

        let quiet = GitLabLogDigest.render(log: "all good\ndone\n", tail: 0, includeErrors: true, grep: "nothing", maxBytes: 5_000)
        #expect(quiet.contains("Error lines: none found."))
        #expect(quiet.contains("Lines matching \"nothing\": none."))
        #expect(!quiet.contains("Last"))

        let long = (1...5_000).map { "line \($0) of the build output with some padding text" }.joined(separator: "\n")
        let transport = FakeTransport([.init(body: long)])
        let output = try await GitLabJobLogsTool().execute(
            Fixture.args(#"{"jobId":77,"tail":2000,"errors":false,"maxBytes":2000}"#), runtime: Fixture.runtime(transport)
        )
        #expect(transport.requests[0].url?.absoluteString == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo/jobs/77/trace")
        #expect(transport.requests[0].value(forHTTPHeaderField: "Accept") == "text/plain")
        #expect(output.hasPrefix("Job 77 in acme/tools/demo. Log: 5000 lines"))
        #expect(output.contains("[truncated: last"))
        #expect(output.hasSuffix("line 5000 of the build output with some padding text"))
        #expect(output.utf8.count < 2_400)
    }
}

@Suite
struct GitLabRendererTests {
    @Test
    func timestampsAndDurationsAreCompact() {
        #expect(GitLabRenderer.short("2026-12-08T17:03:50.123Z") == "2026-12-08 17:03Z")
        #expect(GitLabRenderer.short("2026-12-08T17:03:50Z") == "2026-12-08 17:03Z")
        #expect(GitLabRenderer.short("2026-12-08T17:03:50.123+01:00") == "2026-12-08 17:03+01:00")
        #expect(GitLabRenderer.short(nil) == "-")
        #expect(GitLabRenderer.short("2027-01-31") == "2027-01-31")
        #expect(GitLabRenderer.duration(seconds: 59) == "59s")
        #expect(GitLabRenderer.duration(seconds: 3_725) == "1h2m")
        #expect(GitLabRenderer.duration(seconds: nil) == nil)
        #expect(GitLabRenderer.byteCount(512) == "512 B")
        #expect(GitLabRenderer.accessLevel(30) == "developer (30)")
    }

    @Test
    func mergeRequestStateDistinguishesDrafts() {
        #expect(GitLabRenderer.mergeRequestState(Fixture.json(#"{"state":"opened","draft":true}"#)) == "draft")
        #expect(GitLabRenderer.mergeRequestState(Fixture.json(#"{"state":"opened","work_in_progress":true}"#)) == "draft")
        #expect(GitLabRenderer.mergeRequestState(Fixture.json(#"{"state":"merged","draft":true}"#)) == "merged")
        #expect(GitLabRenderer.mergeRequestState(Fixture.json(#"{"state":"closed"}"#)) == "closed")
    }
}
