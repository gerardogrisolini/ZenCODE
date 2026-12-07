import Foundation
import Testing

@testable import MacosTools

@Suite
struct MacOSDateTests {
    private let rome = TimeZone(identifier: "Europe/Rome")!
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func instant(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: iso)!
    }

    private func parse(_ raw: String, now: String = "2026-10-21T10:30:00+02:00") -> Date? {
        MacOSDate.parse(raw, now: instant(now), timeZone: rome)
    }

    @Test
    func acceptsISO8601WithOffsets() {
        #expect(parse("2026-10-21T15:00:00Z") == instant("2026-10-21T15:00:00Z"))
        #expect(parse("2026-10-21T15:00:00+02:00") == instant("2026-10-21T13:00:00Z"))
        #expect(parse("2026-10-21T15:00:00+0200") == instant("2026-10-21T13:00:00Z"))
        #expect(parse("2026-10-21T15:00:00.250Z") == instant("2026-10-21T15:00:00Z").addingTimeInterval(0.25))
    }





    @Test
    func keepsLocalOffsetsAndJavaScriptMillisecondsIndependent() {
        let before = instant("2026-03-29T00:59:59Z").addingTimeInterval(0.125)
        let after = before.addingTimeInterval(1)
        #expect(MacOSDate.format(before, timeZone: rome) == "2026-03-29T01:59:59+01:00")
        #expect(MacOSDate.format(after, timeZone: utc) == "2026-03-29T01:00:00Z")
        #expect(MacOSDate.format(after, timeZone: rome) == "2026-03-29T03:00:00+02:00")
        #expect(MacOSDate.javaScript(after) == "2026-03-29T01:00:00.125Z")
        #expect(MacOSDate.parseJavaScript(MacOSDate.javaScript(after)) == after)
    }

    @Test
    func concurrentFormatsUseTheRequestedTimeZone() async {
        let date = instant("2026-10-21T15:00:00Z")
        let zones = [utc, rome]
        let expected = ["2026-10-21T15:00:00Z", "2026-10-21T17:00:00+02:00"]
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<32 {
                group.addTask {
                    let index = i % zones.count
                    #expect(MacOSDate.format(date, timeZone: zones[index]) == expected[index])
                    #expect(MacOSDate.parseJavaScript(expected[index]) == date)
                }
            }
        }
    }

    @Test
    func rejectsGarbageAndImpossibleDates() {
        #expect(parse("") == nil)
        #expect(parse("next week") == nil)
        #expect(parse("2026-02-30") == nil)
        #expect(parse("2026-13-01") == nil)
        #expect(parse("2026-10-21 25:00") == nil)
        #expect(parse("21/10/2026") == nil)
    }






    @Test
    func listBoundsMakePlainUntilDaysInclusiveAndRejectInvertedRanges() throws {
        let open = try MacOSDate.listBounds(since: nil, until: nil, action: "list")
        #expect(open.since == nil && open.until == nil)

        let explicit = try MacOSDate.listBounds(since: "2026-10-20T08:00:00Z", until: "2026-10-21T08:00:00Z", action: "list")
        #expect(explicit.since == instant("2026-10-20T08:00:00Z"))
        #expect(explicit.until == instant("2026-10-21T08:00:00Z"))

        // A plain day as `until` extends to the start of the following local day.
        let inclusive = try MacOSDate.listBounds(since: nil, until: "2026-10-21", action: "list")
        let untilDay = try #require(MacOSDate.parse("2026-10-21"))
        #expect(inclusive.until == MacOSDate.startOfNextDay(untilDay))
        #expect(inclusive.since == nil)

        #expect(throws: MacOSControlError.self) {
            try MacOSDate.listBounds(since: "2026-10-21T10:00:00Z", until: "2026-10-21T09:00:00Z", action: "list")
        }
        #expect(throws: MacOSControlError.self) {
            try MacOSDate.listBounds(since: "2026-10-21T10:00:00Z", until: "2026-10-21T10:00:00Z", action: "list")
        }
        #expect(throws: MacOSControlError.self) {
            try MacOSDate.listBounds(since: "bogus", until: nil, action: "list")
        }
    }
}
