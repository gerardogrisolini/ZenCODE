import Foundation

/// Builds the absolute, user-facing URLs shown as sources. Only URLs of the
/// configured site are ever produced.
struct ConfluenceLinks: Sendable {
    let siteURL: URL

    /// `https://host[:port]`, without a trailing slash.
    var origin: String? {
        guard let host = siteURL.host, !host.isEmpty else { return nil }
        return siteURL.port.map { "https://\(host):\($0)" } ?? "https://\(host)"
    }

    /// Resolves a `_links.webui`-style path. Confluence returns such paths
    /// relative to the `/wiki` context path; an absolute URL is kept only when
    /// it belongs to the configured site.
    func absolute(_ path: String?) -> String? {
        guard let origin, var value = path?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              value.utf8.count <= 2_048,
              !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            return nil
        }
        value = value.replacingOccurrences(of: " ", with: "%20")
        if value.hasPrefix("/") {
            guard !value.hasPrefix("//") else { return nil }
            return value.hasPrefix("/wiki/") ? origin + value : origin + "/wiki" + value
        }
        guard let url = URL(string: value), ConfluenceOriginPolicy.isSameOrigin(url, as: siteURL) else { return nil }
        return value
    }

    /// Permanent address of a page, valid for any page ID.
    func page(id: String) -> String? {
        guard let origin, ConfluencePageReference.isValidIdentifier(id) else { return nil }
        return "\(origin)/wiki/pages/viewpage.action?pageId=\(id)"
    }
}

/// A window of rendered text.
struct ConfluenceTextWindow: Sendable, Equatable {
    let text: String
    /// Character offsets of the window in the complete text.
    let start: Int
    let end: Int
    let total: Int

    var isTruncated: Bool { end < total }
}

/// Output limits. ZenCODE cuts a tool output at 12,000 characters, so every
/// tool stays below that and says explicitly what was left out and how to get
/// it, instead of being cut silently.
enum ConfluenceOutputLimits {
    static let defaultBodyCharacters = 8_000
    static let minimumBodyCharacters = 500
    static let maximumBodyCharacters = 10_000
    /// Budget for the entries of a list result.
    static let listCharacters = 9_000
    static let defaultCommentCharacters = 1_200
    static let minimumCommentCharacters = 100
    static let maximumCommentCharacters = 4_000

    static func validated(
        _ value: ConfluenceFlexibleInteger?,
        name: String,
        default defaultValue: Int,
        range: ClosedRange<Int>
    ) throws -> Int {
        guard let value else { return defaultValue }
        guard case let .value(number) = value, range.contains(number) else {
            throw ConfluenceToolsError.invalidArgument(
                "\(name) must be an integer between \(range.lowerBound) and \(range.upperBound) (default \(defaultValue))."
            )
        }
        return number
    }

    /// The characters `offset..<offset + maximumCharacters` of `text`.
    ///
    /// Offsets count `Character`s (extended grapheme clusters), so a window
    /// never splits a UTF-8 sequence, a combining sequence, or an emoji. When
    /// the window ends inside the text, it is shortened to the last line break
    /// of its final fifth, if there is one, to avoid cutting a line.
    static func window(_ text: String, offset: Int, maximumCharacters: Int) -> ConfluenceTextWindow {
        let total = text.count
        let start = min(max(offset, 0), total)
        var end = min(start + max(maximumCharacters, 0), total)
        let startIndex = text.index(text.startIndex, offsetBy: start)
        var endIndex = text.index(startIndex, offsetBy: end - start)
        if end < total, end > start {
            let slice = text[startIndex..<endIndex]
            if let lineBreak = slice.lastIndex(where: \.isNewline) {
                let kept = slice.distance(from: slice.startIndex, to: lineBreak) + 1
                if kept >= (end - start) * 4 / 5 {
                    end = start + kept
                    endIndex = text.index(after: lineBreak)
                }
            }
        }
        return ConfluenceTextWindow(text: String(text[startIndex..<endIndex]), start: start, end: end, total: total)
    }

    /// Cuts `text` at `maximumCharacters`, marking the cut.
    static func clipped(_ text: String, maximumCharacters: Int) -> (text: String, omitted: Int) {
        let window = window(text, offset: 0, maximumCharacters: maximumCharacters)
        return (window.text.trimmingCharacters(in: .whitespacesAndNewlines), window.total - window.end)
    }
}
