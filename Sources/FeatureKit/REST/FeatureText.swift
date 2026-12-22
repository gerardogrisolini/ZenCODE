import Foundation
import ToolCore

/// Bounded text helpers shared by the renderers of the features.
public enum FeatureText {
    public enum Keep: Sendable { case head, tail }

    /// Cuts `text` to at most `maxBytes` UTF-8 bytes on a scalar boundary and
    /// appends (or prepends, for `.tail`) a truncation notice.
    public static func clip(_ text: String, maxBytes: Int, keep: Keep = .head) -> String {
        let limit = max(maxBytes, 0)
        let bytes = Array(text.utf8)
        guard bytes.count > limit else { return text }
        func isContinuation(_ byte: UInt8) -> Bool { byte & 0xC0 == 0x80 }
        switch keep {
        case .head:
            var end = limit
            while end > 0, isContinuation(bytes[end]) { end -= 1 }
            return String(decoding: bytes[..<end], as: UTF8.self)
                + "\n[truncated: first \(end) of \(bytes.count) bytes shown]"
        case .tail:
            var start = bytes.count - limit
            while start < bytes.count, isContinuation(bytes[start]) { start += 1 }
            return "[truncated: last \(bytes.count - start) of \(bytes.count) bytes shown]\n"
                + String(decoding: bytes[start...], as: UTF8.self)
        }
    }

    public static func oneLine(_ text: String?, max: Int = 140) -> String {
        let flattened = (text ?? "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard flattened.count > max else { return flattened }
        return String(flattened.prefix(max - 1)) + "…"
    }

    public static func clamp(_ value: Int?, default defaultValue: Int, in range: ClosedRange<Int>) -> Int {
        min(max(value ?? defaultValue, range.lowerBound), range.upperBound)
    }

    /// Percent-encodes one path segment (slashes included).
    public static func pathSegment(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// `1h2m`, `3m4s`, or `5s`.
    public static func duration(seconds: Int) -> String {
        if seconds >= 3600 { return "\(seconds / 3600)h\(seconds % 3600 / 60)m" }
        if seconds >= 60 { return "\(seconds / 60)m\(seconds % 60)s" }
        return "\(seconds)s"
    }

    /// Splits a log, dropping a byte order mark, the prefix `strip` removes
    /// from each line, and the empty lines at the end.
    public static func logLines(_ log: String, strip: (Substring) -> Substring) -> [Substring] {
        var text = Substring(log)
        if text.hasPrefix("\u{FEFF}") { text = text.dropFirst() }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(strip)
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        return lines
    }

    /// Drops the `2026-12-08T17:03:50.1234567Z ` prefix of a log line.
    public static func dropTimestamp(_ line: Substring) -> Substring? {
        let utf8 = line.utf8
        guard utf8.count > 20,
              utf8[utf8.index(utf8.startIndex, offsetBy: 4)] == UInt8(ascii: "-"),
              utf8[utf8.index(utf8.startIndex, offsetBy: 10)] == UInt8(ascii: "T"),
              let space = line.firstIndex(of: " "),
              line.distance(from: line.startIndex, to: space) <= 34,
              line[line.index(before: space)] == "Z" else {
            return nil
        }
        return line[line.index(after: space)...]
    }

    /// The numbered lines that contain one of `markers`, ignoring case.
    public static func lines(_ lines: [Substring], containing markers: [String]) -> [(number: Int, text: Substring)] {
        lines.enumerated().filter { entry in
            let lowered = entry.element.lowercased()
            return markers.contains(where: lowered.contains)
        }.map { ($0.offset + 1, $0.element) }
    }

    /// Excerpt of a job log: its size, the `errors` (nil to leave them out), the
    /// lines matching `grep`, and the last `tail` lines, within `maxBytes`.
    public static func logExcerpt(
        lines: [Substring],
        byteCount: Int,
        errors: [(number: Int, text: Substring)]?,
        grep: String?,
        tail: Int,
        maxBytes: Int
    ) -> String {
        var sections = ["Log: \(lines.count) lines, \(byteCount) bytes."]
        let budget = max(maxBytes, 1_000)
        var used = 0

        func add(_ entries: [(number: Int, text: Substring)], title: String, none: String, cap: Int) {
            guard !entries.isEmpty else {
                sections.append("\(title)\(none)")
                return
            }
            let numbered = entries.suffix(cap).map { "\($0.number): \(oneLine(String($0.text), max: 400))" }
            let text = clip(numbered.joined(separator: "\n"), maxBytes: budget / 3, keep: .tail)
            used += text.utf8.count
            sections.append("\(title) (\(entries.count) found, last \(min(entries.count, cap)) shown):\n\(text)")
        }

        if let errors { add(errors, title: "Error lines", none: ": none found.", cap: 60) }
        if let grep = grep?.nilIfBlank {
            let matches = Self.lines(lines, containing: [grep.lowercased()])
            add(matches, title: "Lines matching \"\(grep)\"", none: ": none.", cap: 80)
        }
        if tail > 0 {
            let shown = lines.suffix(tail)
            let text = clip(shown.joined(separator: "\n"), maxBytes: max(budget - used, 500), keep: .tail)
            sections.append("Last \(shown.count) lines:\n\(text)")
        }
        return sections.joined(separator: "\n\n")
    }
}
