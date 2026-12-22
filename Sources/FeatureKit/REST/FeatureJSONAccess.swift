import Foundation
import ToolCore

/// Lenient reading of nested JSON payloads by key path; a null counts as absent.
public extension JSONValue {
    private func descend(_ keys: [String]) -> JSONValue? {
        var current = self
        for key in keys {
            guard let next = current.objectValue?[key] else { return nil }
            current = next
        }
        if case .null = current { return nil }
        return current
    }

    func at(_ keys: String...) -> JSONValue? { descend(keys) }

    /// Strings, booleans, and numbers as text; integers without a fraction.
    func str(_ keys: String...) -> String? {
        switch descend(keys) {
        case let .string(value)?: return value
        case let .number(value)?:
            if value.isFinite, value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
            return String(value)
        case let .bool(value)?: return value ? "true" : "false"
        default: return nil
        }
    }

    func int(_ keys: String...) -> Int? { descend(keys)?.intValue }
    func flag(_ keys: String...) -> Bool? { descend(keys)?.boolValue }
    func list(_ keys: String...) -> [JSONValue] { descend(keys)?.arrayValue ?? [] }

    /// Builds a JSON object, dropping absent values.
    static func compactObject(_ pairs: [(String, JSONValue?)]) -> JSONValue {
        .object(pairs.reduce(into: [:]) { object, pair in
            if let value = pair.1 { object[pair.0] = value }
        })
    }

    /// Merges paginated payloads: arrays are concatenated; for objects, the
    /// array-valued members are concatenated and the rest comes from page one.
    static func merging(pages: [JSONValue]) -> JSONValue {
        guard let first = pages.first, pages.count > 1 else { return pages.first ?? .null }
        if first.arrayValue != nil {
            return .array(pages.flatMap { $0.arrayValue ?? [] })
        }
        guard var merged = first.objectValue else { return .array(pages) }
        for page in pages.dropFirst() {
            for (key, value) in page.objectValue ?? [:] {
                if let more = value.arrayValue, let existing = merged[key]?.arrayValue {
                    merged[key] = .array(existing + more)
                }
            }
        }
        return .object(merged)
    }
}

public extension Optional where Wrapped == String {
    var json: JSONValue? { map(JSONValue.string) }
}

public extension Optional where Wrapped == Bool {
    var json: JSONValue? { map(JSONValue.bool) }
}

public extension Optional where Wrapped == Int {
    var json: JSONValue? { map { JSONValue.number(Double($0)) } }
}

public extension Optional where Wrapped == [String] {
    var json: JSONValue? { map { JSONValue.array($0.map(JSONValue.string)) } }
}
