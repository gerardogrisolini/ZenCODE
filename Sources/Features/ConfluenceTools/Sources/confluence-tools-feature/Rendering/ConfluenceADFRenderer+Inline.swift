import Foundation
import ToolCore

extension ConfluenceADFRenderer.Walker {
    // MARK: Inline

    func inline(_ nodes: [JSONValue], depth: Int) -> String {
        guard depth <= limits.maximumDepth else {
            depthLimitReached = true
            return nodes.isEmpty ? "" : ConfluenceADFRenderer.depthNotice
        }
        var result = ""
        for node in nodes {
            guard enter() else { break }
            result += inlineNode(node, depth: depth)
        }
        return result
    }

    private func inlineNode(_ node: JSONValue, depth: Int) -> String {
        let attributes = node["attrs"]
        switch type(of: node) {
        case "text":
            return text(node)
        case "hardBreak":
            return "\n"
        case "mention":
            if let name = label(attributes?["text"]?.stringValue, limit: 120) {
                return name.hasPrefix("@") ? name : "@\(name)"
            }
            return label(attributes?["id"]?.stringValue).map { "@user:\($0)" } ?? "@unknown"
        case "emoji":
            return label(attributes?["text"]?.stringValue, limit: 40)
                ?? label(attributes?["shortName"]?.stringValue, limit: 40) ?? ""
        case "date":
            return date(attributes?["timestamp"])
        case "status":
            return label(attributes?["text"]?.stringValue, limit: 80).map { "[Status: \($0)]" } ?? ""
        case "inlineCard":
            return card(attributes)
        case "mediaInline":
            return media(node)
        case "placeholder":
            return label(attributes?["text"]?.stringValue, limit: 200) ?? ""
        case "inlineExtension":
            return macroNote(attributes)
        default:
            let name = label(type(of: node), limit: 40) ?? "unnamed node"
            unsupportedTypes.insert(name)
            let note = "[Unsupported Confluence content: \(name)]"
            let content = children(of: node)
            if !content.isEmpty {
                return "\(note) \(inline(content, depth: depth + 1))"
            }
            if let text = node["text"]?.stringValue?.nilIfBlank {
                return "\(note) \(text)"
            }
            return note
        }
    }

    private func date(_ value: JSONValue?) -> String {
        let milliseconds = value?.stringValue.flatMap { Double($0) } ?? value?.numberValue
        guard let milliseconds, milliseconds.isFinite, abs(milliseconds) < 1e14 else { return "[date]" }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: Date(timeIntervalSince1970: milliseconds / 1_000))
    }

    private func text(_ node: JSONValue) -> String {
        var value = node["text"]?.stringValue ?? ""
        guard !value.isEmpty else { return "" }
        let marks = node["marks"]?.arrayValue ?? []
        let types = Set(marks.compactMap { $0["type"]?.stringValue })
        if types.contains("code") {
            value = inlineCode(value)
        } else {
            if types.contains("strong") { value = wrap(value, with: "**") }
            if types.contains("em") { value = wrap(value, with: "*") }
            if types.contains("strike") { value = wrap(value, with: "~~") }
        }
        guard let link = marks.first(where: { $0["type"]?.stringValue == "link" }) else { return value }
        let href = link["attrs"]?["href"]?.stringValue
        if href?.trimmingCharacters(in: .whitespaces).hasPrefix("#") == true {
            return value
        }
        guard let target = ConfluenceADFRenderer.safeLinkTarget(href, siteURL: siteURL) else {
            return "\(value) [link omitted: unsupported target]"
        }
        let core = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return value }
        return wrapCore(value) { "[\(self.escapeLinkText($0))](\(target))" }
    }

    /// Applies `transform` to the text without its leading and trailing
    /// whitespace, which Markdown delimiters must not touch.
    private func wrapCore(_ value: String, _ transform: (String) -> String) -> String {
        let leading = value.prefix(while: \.isWhitespace)
        let trailing = String(value.reversed().prefix(while: \.isWhitespace).reversed())
        guard leading.count < value.count else { return value }
        let core = String(value.dropFirst(leading.count).dropLast(trailing.count))
        return leading + transform(core) + trailing
    }

    private func wrap(_ value: String, with delimiter: String) -> String {
        wrapCore(value) { "\(delimiter)\($0)\(delimiter)" }
    }

    private func inlineCode(_ value: String) -> String {
        let flattened = value.replacingOccurrences(of: "\n", with: " ")
        var longestRun = 0
        var run = 0
        for character in flattened {
            run = character == "`" ? run + 1 : 0
            longestRun = max(longestRun, run)
        }
        let delimiter = String(repeating: "`", count: longestRun + 1)
        let padding = flattened.hasPrefix("`") || flattened.hasSuffix("`") ? " " : ""
        return "\(delimiter)\(padding)\(flattened)\(padding)\(delimiter)"
    }

    func escapeLinkText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }
}
