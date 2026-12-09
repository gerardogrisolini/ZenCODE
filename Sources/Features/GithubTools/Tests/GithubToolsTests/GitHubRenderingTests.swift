import Foundation
import Testing
import ToolCore
@testable import GithubTools

@Suite
struct GitHubRenderingTests {
    @Test
    func clipKeepsShortTextAndCutsOnScalarBoundaries() {
        #expect(GitHubText.clip("short", maxBytes: 100) == "short")
        let text = String(repeating: "\u{E8}", count: 50) // 100 bytes: U+00E8 is two UTF-8 bytes
        let head = GitHubText.clip(text, maxBytes: 11)
        #expect(head.hasPrefix(String(repeating: "\u{E8}", count: 5) + "\n[truncated: first 10 of 100 bytes shown]"))
        #expect(!head.contains("\u{FFFD}"))
        let tail = GitHubText.clip(text, maxBytes: 11, keep: .tail)
        #expect(tail == "[truncated: last 10 of 100 bytes shown]\n" + String(repeating: "\u{E8}", count: 5))
        #expect(GitHubText.clip("abc", maxBytes: 0).hasPrefix("\n[truncated"))
    }

    @Test
    func oneLineFlattensAndShortens() {
        #expect(GitHubText.oneLine("  a\n\n b \r\n c ") == "a b c")
        #expect(GitHubText.oneLine(String(repeating: "x", count: 200), max: 10) == String(repeating: "x", count: 9) + "…")
        #expect(GitHubText.oneLine(nil) == "")
    }

    @Test
    func rendersPullRequestLineAndStates() {
        let pr = Fixture.json(#"""
        {"number":12,"state":"open","draft":true,"title":"Add\nthing","user":{"login":"ann"},
         "head":{"label":"ann:feature","ref":"feature"},"base":{"ref":"main"},"updated_at":"2026-12-08T17:03:50Z"}
        """#)
        #expect(GitHubRenderer.pullRequestLine(pr) == "#12 [draft] Add thing — @ann, ann:feature → main, updated 2026-12-08 17:03Z")
        #expect(GitHubRenderer.pullRequestState(Fixture.json(#"{"state":"closed","merged_at":"2026-12-08T17:03:50Z"}"#)) == "merged")
        #expect(GitHubRenderer.pullRequestState(Fixture.json(#"{"state":"closed","merged_at":null}"#)) == "closed")
    }

    @Test
    func pullRequestDetailReportsMergeability() {
        let pr = Fixture.json(#"""
        {"number":7,"state":"open","title":"T","user":{"login":"ann"},"head":{"label":"ann:f","sha":"abcdef1234"},
         "base":{"ref":"main"},"mergeable":false,"mergeable_state":"dirty","additions":3,"deletions":1,
         "changed_files":2,"commits":1,"comments":0,"review_comments":4,"labels":[{"name":"bug"}],
         "requested_reviewers":[{"login":"bob"}],"requested_teams":[{"slug":"core"}]}
        """#)
        let text = GitHubRenderer.pullRequestDetail(pr)
        #expect(text.contains("Mergeable: no; merge state: dirty"))
        #expect(text.contains("Changes: +3 −1 in 2 files, 1 commits, 0 comments, 4 review comments"))
        #expect(text.contains("Requested reviewers: bob, team:core"))
        #expect(text.contains("Labels: bug"))
        let unknown = GitHubRenderer.pullRequestDetail(Fixture.json(#"{"number":1,"state":"open","mergeable":null}"#))
        #expect(unknown.contains("Mergeable: unknown"))
    }

    @Test
    func reviewSummaryKeepsTheLatestDecisionPerReviewer() {
        let reviews = Fixture.json(#"""
        [{"user":{"login":"bob"},"state":"CHANGES_REQUESTED","submitted_at":"2026-12-01T10:00:00Z"},
         {"user":{"login":"cy"},"state":"COMMENTED","submitted_at":"2026-12-01T11:00:00Z"},
         {"user":{"login":"bob"},"state":"APPROVED","submitted_at":"2026-12-02T10:00:00Z"},
         {"user":{"login":"bob"},"state":"COMMENTED","submitted_at":"2026-12-03T10:00:00Z"},
         {"user":{"login":"dee"},"state":"PENDING"}]
        """#).arrayValue ?? []
        #expect(GitHubRenderer.reviewSummary(reviews) == "Reviews: @bob APPROVED (2026-12-02 10:00Z); @cy COMMENTED (2026-12-01 11:00Z)")
        #expect(GitHubRenderer.reviewSummary([]) == "Reviews: none")
    }

    @Test
    func checksSummaryListsFailingAndPendingRuns() {
        let runs = Fixture.json(#"""
        [{"id":1,"name":"lint","status":"completed","conclusion":"success"},
         {"id":2,"name":"build","status":"completed","conclusion":"failure"},
         {"id":3,"name":"deploy","status":"in_progress","conclusion":null}]
        """#).arrayValue ?? []
        let text = GitHubRenderer.checksSummary(runs, sha: "abcdef1234567")
        #expect(text.hasPrefix("Checks (head abcdef1): 3 total — 1 failure, 1 in_progress, 1 success"))
        #expect(text.contains("✗ build [failure] check/job id 2"))
        #expect(text.contains("… deploy [in_progress] check/job id 3"))
        #expect(!text.contains("lint"))
    }

    @Test
    func jobBlockShowsOnlyFailedSteps() {
        let job = Fixture.json(#"""
        {"id":99887766554,"name":"test (macos)","status":"completed","conclusion":"failure",
         "started_at":"2026-12-08T10:00:00Z","completed_at":"2026-12-08T10:03:12Z",
         "steps":[{"number":1,"name":"Checkout","conclusion":"success"},
                  {"number":5,"name":"Run tests","conclusion":"failure"},
                  {"number":6,"name":"Upload","conclusion":"skipped"}]}
        """#)
        #expect(GitHubRenderer.jobBlock(job)
            == "job 99887766554 [completed/failure] test (macos) (3m12s)\n  ✗ step 5: Run tests [failure]")
    }

    @Test
    func runLineIsCompact() {
        let run = Fixture.json(#"""
        {"id":123456789012,"name":"CI","run_number":42,"status":"completed","conclusion":"success",
         "head_branch":"main","event":"push","head_sha":"0123456789abcdef","created_at":"2026-12-08T09:00:00Z",
         "display_title":"Fix parser"}
        """#)
        #expect(GitHubRenderer.runLine(run)
            == "run 123456789012 [completed/success] CI #42 — main, push, 0123456, 2026-12-08 09:00Z — Fix parser")
    }

    @Test
    func logDigestStripsTimestampsAndFindsErrors() {
        let log = "\u{FEFF}" + [
            "2026-12-08T10:00:00.1234567Z ##[group]Run swift test",
            "2026-12-08T10:00:01.1234567Z Compiling Foo",
            "2026-12-08T10:00:02.1234567Z ##[error]Process completed with exit code 1.",
            "2026-12-08T10:00:03.1234567Z Cleaning up",
            ""
        ].joined(separator: "\r\n")
        let lines = GitHubLogDigest.lines(of: log)
        #expect(lines.map(String.init) == ["##[group]Run swift test", "Compiling Foo", "##[error]Process completed with exit code 1.", "Cleaning up"])

        let digest = GitHubLogDigest.render(log: log, tail: 2, includeErrors: true, grep: "compiling", maxBytes: 5_000)
        #expect(digest.contains("Log: 4 lines"))
        #expect(digest.contains("Error lines (1 found, last 1 shown):\n3: ##[error]Process completed with exit code 1."))
        #expect(digest.contains("Lines matching \"compiling\" (1 found, last 1 shown):\n2: Compiling Foo"))
        #expect(digest.hasSuffix("Last 2 lines:\n##[error]Process completed with exit code 1.\nCleaning up"))
    }

    @Test
    func logDigestFallsBackToErrorLookingLinesAndHonorsTheByteLimit() {
        let noisy = (1...5_000).map { "line \($0) of ordinary output" } + ["fatal: could not read", "done"]
        let log = noisy.joined(separator: "\n")
        let digest = GitHubLogDigest.render(log: log, tail: 2_000, includeErrors: true, grep: nil, maxBytes: 2_000)
        #expect(digest.contains("5001: fatal: could not read"))
        #expect(digest.hasSuffix("fatal: could not read\ndone"))
        #expect(digest.contains("[truncated: last"))
        #expect(digest.utf8.count < 2_600)

        let clean = GitHubLogDigest.render(log: "all good\nbye", tail: 0, includeErrors: true, grep: "zzz", maxBytes: 1_000)
        #expect(clean.contains("Error lines: none found."))
        #expect(clean.contains("Lines matching \"zzz\": none."))
        #expect(!clean.contains("Last"))
    }

    @Test
    func timestampStrippingLeavesOrdinaryLinesAlone() {
        #expect(GitHubLogDigest.stripTimestamp("2026-12-08 is a date in a normal sentence") == "2026-12-08 is a date in a normal sentence")
        #expect(GitHubLogDigest.stripTimestamp("short") == "short")
    }

    @Test
    func releaseAndIssueLines() {
        let release = Fixture.json(#"{"id":5,"tag_name":"v1.2.0","name":"One two","draft":false,"prerelease":true,"published_at":"2026-12-01T08:00:00Z"}"#)
        #expect(GitHubRenderer.releaseLine(release) == "release 5 v1.2.0 [prerelease] — One two, published 2026-12-01 08:00Z")
        let issue = Fixture.json(#"{"number":3,"state":"open","title":"Crash","user":{"login":"ann"},"comments":2,"updated_at":"2026-12-01T08:00:00Z","labels":[{"name":"bug"}]}"#)
        #expect(GitHubRenderer.issueLine(issue) == "#3 [open] Crash — @ann, 2 comments, updated 2026-12-01 08:00Z {bug}")
    }
}
